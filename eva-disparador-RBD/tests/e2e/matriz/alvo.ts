// Alvo da matriz de entrada: onde os testes rodam.
//  - "ci": pilha descartável / CI, rede isolada, Supabase e BFF sintéticos (padrão).
//  - "homolog": homologação (projeto tvgxoxlpdpwxbndlncdy; crm-homolog e paciente-homolog),
//    só contas *@eva-homolog.test criadas pelo seed scripts/homolog. Nunca dado real.
//  - "producao": SÓ o smoke sem login (tests/e2e/matriz/smoke-producao.spec.ts). Em produção é
//    proibido criar conta, errar senha ou PIN de propósito ou disparar OTP.
import { test } from "@playwright/test";

export const REF_HOMOLOG = "tvgxoxlpdpwxbndlncdy";
export const REF_PRODUCAO = "cuzhggjtfamlhdvbzafj";
export const HOSTS_PRODUCAO = ["crm.yattatecnologia.com", "app.mobimedical.com.br"];
export const HOSTS_HOMOLOG = [
  "crm-homolog.yattatecnologia.com",
  "paciente-homolog.yattatecnologia.com",
];

export type ModoMatriz = "ci" | "homolog" | "producao";
export type AlvoMatriz = { modo: ModoMatriz; baseUrl: string };

export function resolverAlvo(env: NodeJS.ProcessEnv = process.env): AlvoMatriz {
  const pedido = env.EVA_MATRIZ_ALVO;
  const modo: ModoMatriz =
    pedido === "homolog" ? "homolog" : pedido === "producao" ? "producao" : "ci";
  const baseUrl = env.EVA_MATRIZ_BASE_URL ?? env.EVA_E2E_APP_ORIGIN ?? "http://127.0.0.1:3101";
  const host = new URL(baseUrl).hostname;
  if (modo === "homolog") {
    const supabase = env.EVA_MATRIZ_SUPABASE_URL ?? "";
    if (supabase.includes(REF_PRODUCAO) || (supabase && !supabase.includes(REF_HOMOLOG)))
      throw new Error(
        "MATRIZ_ALVO_RECUSADO: o Supabase da homologação é o projeto tvgxoxlpdpwxbndlncdy.",
      );
    // O app pode estar nos hosts de homologação ou em loopback compilado contra o Supabase de
    // homologação (quando crm-homolog ainda não tem DNS). Em loopback o projeto é obrigatório.
    const loopback = ["127.0.0.1", "localhost"].includes(host);
    if (!HOSTS_HOMOLOG.includes(host) && !(loopback && supabase.includes(REF_HOMOLOG)))
      throw new Error(
        `MATRIZ_ALVO_RECUSADO: homologação aceita só ${HOSTS_HOMOLOG.join(" e ")} ou loopback com o Supabase de homologação.`,
      );
  }
  if (modo === "producao" && !HOSTS_PRODUCAO.includes(host))
    throw new Error(`MATRIZ_ALVO_RECUSADO: produção aceita só ${HOSTS_PRODUCAO.join(" e ")}.`);
  if (modo === "ci" && (HOSTS_PRODUCAO.includes(host) || HOSTS_HOMOLOG.includes(host)))
    throw new Error("MATRIZ_ALVO_RECUSADO: o modo ci roda só em loopback.");
  return { modo, baseUrl };
}

export const alvo: AlvoMatriz = resolverAlvo();

/** Pula o teste fora dos modos permitidos (ex.: fixture que só existe na homologação). */
export function exigirModo(...modos: ModoMatriz[]) {
  test.skip(!modos.includes(alvo.modo), `Caso só roda em: ${modos.join(", ")}.`);
}
