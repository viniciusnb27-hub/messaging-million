// Configuração comum dos testes k6 da MobiMedical (licitação).
//
// Variáveis (todas por -e NOME=valor no k6):
//   PERFIL        1x | 20x | rampa   (padrão 1x; ver perfis abaixo)
//   SUPABASE_URL  https://tvgxoxlpdpwxbndlncdy.supabase.co (homologação)
//   ANON_KEY      chave publicável da homologação
//   APP_URL       BFF do portal (container de carga), ex.: http://carga-bff:3000
//   PATIENT_HOST  Host enviado ao BFF de carga (padrão app.mobimedical.com.br:
//                 a imagem atual só aceita esse Host; a conexão vai para o container
//                 de carga pela rede interna, nunca para o portal real)
//   SENHA         senha dos usuários de carga (nunca no repositório)
//   VIDAS_MAX     maior número de vida carregado (carga.gerar); padrão 88000
//
// Trava: recusa a URL da produção. Carga só na homologação.

import { fail } from "k6";

export const SUPABASE_URL = (
  __ENV.SUPABASE_URL || "https://tvgxoxlpdpwxbndlncdy.supabase.co"
).replace(/\/+$/, "");
export const ANON_KEY = __ENV.ANON_KEY || "";
export const APP_URL = (__ENV.APP_URL || "http://carga-bff:3000").replace(/\/+$/, "");
export const PATIENT_HOST = __ENV.PATIENT_HOST || "app.mobimedical.com.br";
export const PERFIL = __ENV.PERFIL || "1x";
export const VIDAS_MAX = Number(__ENV.VIDAS_MAX || 88000);

if (SUPABASE_URL.includes("cuzhggjtfamlhdvbzafj"))
  fail("TRAVA: teste de carga nunca roda na produção");

// Taxas de pico por segundo (seção 2 do relatório). 20x = 20 vezes o 1x.
// O 1x vem das premissas de Almirante Tamandaré (IBGE 2025: 125.861 hab.).
const PICO_1X = {
  planos: 0.6, // visitas/s na página de planos na hora de pico da campanha
  cadastro: 0.25, // cadastros/s (840/h no dia de pico)
  login: 0.55, // logins/s (1.888/h)
  portal: 2.6, // operações/s no portal logado (login x 5 chamadas)
  checkout: 0.15, // compras/s (484/h)
  webhook: 2.0, // webhooks/s (rajada do vencimento)
};

export function taxa(fluxo) {
  const fator = PERFIL === "20x" ? 20 : PERFIL === "rampa" ? 20 : 1;
  return Math.max(1, Math.round(PICO_1X[fluxo] * fator * 10) / 10);
}

// Cenário de taxa constante (ou rampa até 20x em 4 degraus).
export function cenario(fluxo, duracao = __ENV.DURACAO || "3m") {
  const alvo = taxa(fluxo);
  if (PERFIL === "rampa") {
    return {
      executor: "ramping-arrival-rate",
      startRate: Math.max(1, Math.round(alvo / 20)),
      timeUnit: "1s",
      preAllocatedVUs: Math.ceil(alvo * 4),
      maxVUs: Math.ceil(alvo * 20),
      stages: [
        { target: Math.ceil(alvo / 4), duration: "1m" },
        { target: Math.ceil(alvo / 2), duration: "1m" },
        { target: alvo, duration: "1m" },
        { target: alvo * 2, duration: "1m" },
      ],
    };
  }
  return {
    executor: "constant-arrival-rate",
    rate: Math.ceil(alvo),
    timeUnit: "1s",
    duration: duracao,
    preAllocatedVUs: Math.ceil(alvo * 4),
    maxVUs: Math.ceil(alvo * 20) + 10,
  };
}

export const LIMITES = {
  http_req_failed: ["rate<0.01"],
  http_req_duration: ["p(95)<2000"],
};

export function vidaAleatoria() {
  // Vida = titular * 4 + j (carga.gerar). Só titulares (j = 0) têm contrato.
  const titulares = Math.floor(VIDAS_MAX / 4);
  return 4 * (1 + Math.floor(Math.random() * titulares));
}

export function cpfDaVida(v) {
  const base = `8${String(v).padStart(8, "0")}`;
  let s = 0;
  for (let i = 0; i < 9; i++) s += Number(base[i]) * (10 - i);
  let d1 = (s * 10) % 11;
  if (d1 === 10) d1 = 0;
  s = 0;
  for (let i = 0; i < 9; i++) s += Number(base[i]) * (11 - i);
  s += d1 * 2;
  let d2 = (s * 10) % 11;
  if (d2 === 10) d2 = 0;
  return `${base}${d1}${d2}`;
}

// Cookies do BFF são __Host-/Secure: o k6 não os devolve em http://, então
// guardamos e mandamos à mão.
export function guardarCookies(jar, res) {
  const raw = res.headers["Set-Cookie"];
  const lista = Array.isArray(raw) ? raw : raw ? raw.split(/,(?=\s*__Host-)/) : [];
  for (const c of lista) {
    const [par] = c.split(";");
    const i = par.indexOf("=");
    const nome = par.slice(0, i).trim();
    const valor = par.slice(i + 1);
    if (/Max-Age=0/i.test(c) || valor === "") delete jar[nome];
    else jar[nome] = valor;
  }
}

export function cabecalhoCookie(jar) {
  return Object.entries(jar)
    .map(([k, v]) => `${k}=${v}`)
    .join("; ");
}

export function headersBff(jar, extra = {}) {
  return {
    host: PATIENT_HOST,
    "x-forwarded-proto": "https",
    origin: `https://${PATIENT_HOST}`,
    "sec-fetch-site": "same-origin",
    "content-type": "application/json",
    cookie: cabecalhoCookie(jar),
    ...extra,
  };
}
