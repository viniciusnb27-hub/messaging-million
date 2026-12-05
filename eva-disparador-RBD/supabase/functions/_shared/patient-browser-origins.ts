import { PATIENT_ORIGIN_ENV, resolvePatientOrigin } from "./patient-origin.ts";

// Origem antiga do portal (até 26/10). Com a produção na origem da marca
// (https://app.mobimedical.com.br), a antiga continua aceita só para chamadas do
// navegador durante a virada: abas abertas antes do 301 não quebram (PR #712,
// Trem 47). Homologação e qualquer outra origem configurada não herdam alias.
export const LEGACY_PATIENT_ORIGIN = "https://paciente.yattatecnologia.com";
const BRAND_PATIENT_ORIGIN = "https://app.mobimedical.com.br";
const PATIENT_ORIGIN_ALIASES: Record<string, readonly string[]> = {
  [BRAND_PATIENT_ORIGIN]: [LEGACY_PATIENT_ORIGIN],
};

export function patientBrowserOrigins(raw: string | null | undefined): string[] {
  const origin = resolvePatientOrigin(raw);
  return [origin, ...(PATIENT_ORIGIN_ALIASES[origin] ?? [])];
}

export function configuredPatientBrowserOrigins(): string[] {
  const deno = (globalThis as { Deno?: { env?: { get(name: string): string | undefined } } }).Deno;
  return patientBrowserOrigins(deno?.env?.get(PATIENT_ORIGIN_ENV));
}
