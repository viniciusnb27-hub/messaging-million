// BFF do portal (Node, src/lib/patient-auth-server.ts) contra o Supabase simulado.
// Mede o custo do servidor da Eva: página de planos, login por PIN e portal
// logado (proxy de RPC). O tempo do banco entra como a latência fixa do
// simulador (SIM_LATENCY_MS), não como banco real.
//
//   k6 run -e PERFIL=20x -e APP_URL=http://carga-bff:3000 bff-portal.js

import http from "k6/http";
import { check } from "k6";
import { Trend } from "k6/metrics";
import {
  APP_URL,
  LIMITES,
  cenario,
  cpfDaVida,
  guardarCookies,
  headersBff,
  vidaAleatoria,
  PATIENT_HOST,
} from "./lib.js";

const tLogin = new Trend("t_login_pin", true);
const tProxy = new Trend("t_portal_rpc", true);
const tPlanos = new Trend("t_planos", true);

export const options = {
  scenarios: {
    planos: { ...cenario("planos"), exec: "planos" },
    login_e_portal: { ...cenario("login"), exec: "loginEPortal" },
  },
  thresholds: { ...LIMITES, t_login_pin: ["p(95)<3000"], t_portal_rpc: ["p(95)<3000"] },
  summaryTrendStats: ["avg", "med", "p(90)", "p(95)", "p(99)", "max"],
};

const PORTAL_RPCS = [
  "eva_patient_plan_self_context",
  "eva_patient_plan_financial_context",
  "eva_client_payment_snapshot",
  "eva_patient_terms_status",
  "eva_clinic_patient_self_context",
];

export function planos() {
  const h = { host: PATIENT_HOST, "x-forwarded-proto": "https" };
  const page = http.get(`${APP_URL}/planos`, { headers: h, tags: { nome: "GET /planos" } });
  const api = http.get(`${APP_URL}/api/patient-public/plans`, {
    headers: h,
    tags: { nome: "GET plans api" },
  });
  tPlanos.add(page.timings.duration + api.timings.duration);
  check(page, { "planos 200": (r) => r.status === 200 });
  check(api, { "plans api 200": (r) => r.status === 200 && (r.json().plans || []).length >= 3 });
}

export function loginEPortal() {
  const jar = {};
  const cpf = cpfDaVida(vidaAleatoria());
  const login = http.post(
    `${APP_URL}/api/patient-auth/pin/login`,
    JSON.stringify({ cpf, pin: "4829" }),
    {
      headers: headersBff(jar),
      tags: { nome: "POST pin/login" },
    },
  );
  tLogin.add(login.timings.duration);
  if (
    !check(login, { "login 200": (r) => r.status === 200 && r.json("state") === "authenticated" })
  )
    return;
  guardarCookies(jar, login);
  // Portal logado: 5 chamadas da tela inicial, uma depois da outra (como o app).
  for (const name of PORTAL_RPCS) {
    const r = http.post(
      `${APP_URL}/api/patient-auth/proxy`,
      JSON.stringify({ kind: "rpc", name, args: {} }),
      {
        headers: headersBff(jar),
        tags: { nome: "POST proxy rpc" },
      },
    );
    tProxy.add(r.timings.duration);
    check(r, { "proxy 200": (x) => x.status === 200 });
  }
}
