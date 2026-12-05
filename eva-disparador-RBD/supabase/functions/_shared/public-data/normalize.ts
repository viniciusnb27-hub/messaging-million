import type { PublicDataCapability } from "./provider.ts";

const cnpjFirstDvWeights = [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];
const cnpjSecondDvWeights = [6, ...cnpjFirstDvWeights];

function cnpjCheckDigit(value: string, weights: number[]): string {
  const sum = [...value].reduce(
    (total, character, index) => total + (character.charCodeAt(0) - 48) * weights[index],
    0,
  );
  const remainder = sum % 11;
  return String(remainder < 2 ? 0 : 11 - remainder);
}

/** Normalize and validate legacy numeric and Receita Federal alphanumeric CNPJs. */
export function normalizeCnpj(value: string): string {
  if (!/^[0-9A-Za-z.\-/\s]+$/.test(value)) throw new Error("invalid_cnpj");
  const normalized = value.toUpperCase().replace(/[.\-/\s]/g, "");
  if (!/^[0-9A-Z]{12}[0-9]{2}$/.test(normalized)) throw new Error("invalid_cnpj");

  const base = normalized.slice(0, 12);
  const firstDigit = cnpjCheckDigit(base, cnpjFirstDvWeights);
  const secondDigit = cnpjCheckDigit(`${base}${firstDigit}`, cnpjSecondDvWeights);
  if (normalized.slice(-2) !== `${firstDigit}${secondDigit}`) throw new Error("invalid_cnpj");
  return normalized;
}

/** Retained name for existing Trusted Data callers; values now include letters. */
export function cnpjDigits(value: string) {
  return normalizeCnpj(value);
}
export function cepDigits(value: string) {
  const digits = value.replace(/\D/g, "");
  if (!/^\d{8}$/.test(digits)) throw new Error("invalid_cep");
  return digits;
}
export function dddDigits(value: string) {
  const digits = value.replace(/\D/g, "");
  if (!/^\d{2}$/.test(digits)) throw new Error("invalid_ddd");
  return digits;
}

export function normalize(
  capability: PublicDataCapability,
  payload: unknown,
): Record<string, unknown> | unknown[] {
  if (payload === null || typeof payload !== "object") throw new Error("schema_drift");
  if (capability === "company.cnpj.lookup") {
    const p = (Array.isArray(payload) ? payload[0] : payload) as Record<string, unknown>;
    if (!p || typeof p !== "object") throw new Error("schema_drift");
    const basic = (p.basic && typeof p.basic === "object" ? p.basic : p) as Record<string, unknown>;
    if (!("razao_social" in p) && !("razaoSocial" in basic) && !("nome" in p) && !("basic" in p))
      throw new Error("schema_drift");
    const rawCnpj = p.cnpj ?? basic.cnpj;
    const normalizedCnpj =
      rawCnpj === undefined || rawCnpj === null || String(rawCnpj).trim() === ""
        ? ""
        : normalizeCnpj(String(rawCnpj));
    return {
      cnpj: normalizedCnpj,
      legal_name: basic.razao_social ?? basic.razaoSocial ?? p.razao_social ?? p.nome ?? null,
      trade_name: basic.nome_fantasia ?? basic.nomeFantasia ?? null,
      registration_status: basic.situacao ?? basic.status ?? p.situacao ?? null,
      opened_at: basic.data_inicio_atividade ?? basic.dataInicioAtividade ?? null,
      legal_nature: basic.natureza_juridica ?? basic.naturezaJuridica ?? null,
      size: basic.porte ?? null,
      primary_activity: basic.cnae_fiscal_descricao ?? basic.cnaeFiscalDescricao ?? null,
      address: p.address ?? null,
      tax: p.tax ?? null,
      secondary_activities: Array.isArray(p.atividade_secundaria)
        ? p.atividade_secundaria
        : Array.isArray(p.secondary_activities)
          ? p.secondary_activities
          : [],
    };
  }
  return Array.isArray(payload) ? payload : (payload as Record<string, unknown>);
}
