// Supabase real da homologação: login (GoTrue, senha) + tela inicial do portal
// (5 RPCs pelo PostgREST, com o portão eva_enforce_patient_data_api em cada
// requisição). Usa a coorte de carga SEM conta nativa (titulares 64.545 a
// 66.544 de carga.gerar), que o portão libera enquanto o rollout nativo está
// desligado; as RPCs e as tabelas são as mesmas do paciente real.
//
//   k6 run -e PERFIL=1x -e ANON_KEY=... -e SENHA=... supabase-portal.js
//
// A rede VPS (França) -> Supabase (São Paulo) soma ~200 ms por chamada; a
// métrica t_rtt (GET /auth/v1/health) mede essa base para descontar.

import http from "k6/http";
import { check } from "k6";
import { Trend, Counter } from "k6/metrics";
import { ANON_KEY, LIMITES, SUPABASE_URL, cenario } from "./lib.js";

const SENHA = __ENV.SENHA || "";
const T_DE = Number(__ENV.TITULAR_DE || 64545);
const T_ATE = Number(__ENV.TITULAR_ATE || 66544);
const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const PRODUTO = "60e500c3-3bb8-44dc-be99-22243e1b2506";

const tLogin = new Trend("t_login_gotrue", true);
const tRpc = new Trend("t_portal_rpc", true);
const tRtt = new Trend("t_rtt", true);
const limitado = new Counter("login_429");

export const options = {
  scenarios: {
    login_e_portal: { ...cenario("login"), exec: "loginEPortal" },
    rtt: {
      executor: "constant-arrival-rate",
      rate: 1,
      timeUnit: "1s",
      duration: __ENV.DURACAO || "3m",
      preAllocatedVUs: 2,
      exec: "rtt",
    },
  },
  thresholds: {
    ...LIMITES,
    t_portal_rpc: ["p(95)<3000"],
    // Submétricas só para o resumo trazer cada RPC separada.
    ...Object.fromEntries(
      [
        "eva_patient_plan_self_context",
        "eva_clinic_patient_self_context",
        "eva_client_payment_snapshot",
        "eva_client_health_snapshot",
        "eva_clinic_patient_readiness",
      ].map((n) => [`t_portal_rpc{nome:${n}}`, ["p(95)<60000"]]),
    ),
  },
  summaryTrendStats: ["avg", "med", "p(90)", "p(95)", "p(99)", "max"],
};

const uuid = (dom, n) =>
  `c4a0${String(dom).padStart(4, "0")}-0000-4000-8000-${String(n).padStart(12, "0")}`;

export function rtt() {
  const r = http.get(`${SUPABASE_URL}/auth/v1/health`, {
    headers: { apikey: ANON_KEY },
    tags: { nome: "health" },
  });
  tRtt.add(r.timings.duration);
}

export function loginEPortal() {
  const t = T_DE + Math.floor(Math.random() * (T_ATE - T_DE + 1));
  const v = t * 4;
  const login = http.post(
    `${SUPABASE_URL}/auth/v1/token?grant_type=password`,
    JSON.stringify({ email: `carga${v}@eva-homolog.test`, password: SENHA }),
    { headers: { apikey: ANON_KEY, "content-type": "application/json" }, tags: { nome: "login" } },
  );
  tLogin.add(login.timings.duration);
  if (login.status === 429) limitado.add(1);
  if (!check(login, { "login 200": (r) => r.status === 200 })) return;
  const h = {
    apikey: ANON_KEY,
    authorization: `Bearer ${login.json("access_token")}`,
    "content-type": "application/json",
  };
  const cliente = uuid(1, v);
  const chamadas = [
    ["eva_patient_plan_self_context", {}],
    ["eva_clinic_patient_self_context", {}],
    ["eva_client_payment_snapshot", { p_empresa_id: EMPRESA, p_product_id: PRODUTO }],
    [
      "eva_client_health_snapshot",
      { p_empresa_id: EMPRESA, p_product_id: PRODUTO, p_beneficiary_client_id: cliente },
    ],
    [
      "eva_clinic_patient_readiness",
      { p_empresa_id: EMPRESA, p_product_id: PRODUTO, p_beneficiary_client_id: cliente },
    ],
  ];
  for (const [nome, args] of chamadas) {
    const r = http.post(`${SUPABASE_URL}/rest/v1/rpc/${nome}`, JSON.stringify(args), {
      headers: h,
      tags: { nome },
    });
    tRpc.add(r.timings.duration, { nome });
    check(r, { "rpc 200": (x) => x.status === 200 });
  }
}
