// Só o portal logado (PostgREST + banco), sem o login a cada iteração.
// O setup entra com POOL usuários de carga (poucos, abaixo do limite de login
// por IP do GoTrue) e as iterações reusam esses tokens na taxa do perfil.
// Mede se o banco aguenta a taxa de RPC do 1x/20x.
//
//   k6 run -e PERFIL=20x -e ANON_KEY=... -e SENHA=... supabase-rpc.js

import http from "k6/http";
import { check, fail, sleep } from "k6";
import { Trend } from "k6/metrics";
import { ANON_KEY, LIMITES, SUPABASE_URL, cenario } from "./lib.js";

const SENHA = __ENV.SENHA || "";
const POOL = Number(__ENV.POOL || 40);
const T_DE = Number(__ENV.TITULAR_DE || 64545);
const EMPRESA = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const PRODUTO = "60e500c3-3bb8-44dc-be99-22243e1b2506";
const RPCS = [
  "eva_patient_plan_self_context",
  "eva_clinic_patient_self_context",
  "eva_client_payment_snapshot",
  "eva_client_health_snapshot",
  "eva_clinic_patient_readiness",
];

const tRpc = new Trend("t_portal_rpc", true);

export const options = {
  setupTimeout: "5m",
  scenarios: { portal: { ...cenario("portal"), exec: "portal" } },
  thresholds: {
    ...LIMITES,
    ...Object.fromEntries(RPCS.map((n) => [`t_portal_rpc{nome:${n}}`, ["p(95)<60000"]])),
  },
  summaryTrendStats: ["avg", "med", "p(90)", "p(95)", "p(99)", "max"],
};

const uuid = (dom, n) =>
  `c4a0${String(dom).padStart(4, "0")}-0000-4000-8000-${String(n).padStart(12, "0")}`;

export function setup() {
  const sessoes = [];
  for (let i = 0; i < POOL; i++) {
    const v = (T_DE + i * 37) * 4;
    const r = http.post(
      `${SUPABASE_URL}/auth/v1/token?grant_type=password`,
      JSON.stringify({ email: `carga${v}@eva-homolog.test`, password: SENHA }),
      { headers: { apikey: ANON_KEY, "content-type": "application/json" } },
    );
    if (r.status === 200) sessoes.push({ v, token: r.json("access_token") });
    sleep(0.5);
  }
  if (sessoes.length < 5) fail(`login do pool falhou (${sessoes.length}/${POOL})`);
  return { sessoes };
}

export function portal({ sessoes }) {
  const s = sessoes[Math.floor(Math.random() * sessoes.length)];
  const nome = RPCS[Math.floor(Math.random() * RPCS.length)];
  const cliente = uuid(1, s.v);
  const args =
    nome === "eva_client_payment_snapshot"
      ? { p_empresa_id: EMPRESA, p_product_id: PRODUTO }
      : nome === "eva_client_health_snapshot" || nome === "eva_clinic_patient_readiness"
        ? { p_empresa_id: EMPRESA, p_product_id: PRODUTO, p_beneficiary_client_id: cliente }
        : {};
  const r = http.post(`${SUPABASE_URL}/rest/v1/rpc/${nome}`, JSON.stringify(args), {
    headers: {
      apikey: ANON_KEY,
      authorization: `Bearer ${s.token}`,
      "content-type": "application/json",
    },
    tags: { nome },
  });
  tRpc.add(r.timings.duration, { nome });
  check(r, { "rpc 200": (x) => x.status === 200 });
}
