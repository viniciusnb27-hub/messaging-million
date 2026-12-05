// Origem pública do portal do paciente aceita pelas Edge Functions.
// Produção usa o padrão. A homologação define EVA_CLINIC_PATIENT_ORIGIN com a
// própria origem (ex.: https://paciente-homolog.yattatecnologia.com), que então
// substitui a de produção. Só uma origem exata `https://<host>` é aceita: sem
// porta, caminho, barra final ou curinga. Valor inválido cai na produção.
export const PRODUCTION_PATIENT_ORIGIN = "https://app.mobimedical.com.br";
export const PATIENT_ORIGIN_ENV = "EVA_CLINIC_PATIENT_ORIGIN";

const EXACT_HTTPS_ORIGIN =
  /^https:\/\/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$/;

export function resolvePatientOrigin(raw: string | null | undefined): string {
  const value = raw?.trim() ?? "";
  return EXACT_HTTPS_ORIGIN.test(value) ? value : PRODUCTION_PATIENT_ORIGIN;
}

export function configuredPatientOrigin(): string {
  const deno = (globalThis as { Deno?: { env?: { get(name: string): string | undefined } } }).Deno;
  return resolvePatientOrigin(deno?.env?.get(PATIENT_ORIGIN_ENV));
}
