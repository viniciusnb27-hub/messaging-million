import { readFile } from "node:fs/promises";
import type { TenantConfig } from "@yatta/tenant-config";
import { resolveWorkspacePath } from "./workspace-paths.js";

/**
 * Padrões sugeridos de juros, multa e mora (`chargeTerms.suggestedDefaults` em
 * config/tenants/<slug>/business-rules.json). Viajam para o web e para o tenant
 * provisionado em `metadata.chargeTermsDefaults`, campo livre do schema, sem
 * mudar o contrato de packages/tenant-config. São só sugestões: a tela
 * pré-preenche e o operador pode alterar em cada cobrança (docs/28, seção 2).
 */

export const CHARGE_TERMS_KINDS = [
  "vehicleSale",
  "vehicleRental",
  "propertyLease",
  "manualCharge",
] as const;
export type ChargeTermsKind = (typeof CHARGE_TERMS_KINDS)[number];

export interface SuggestedChargeTerms {
  financingMonthlyRateBasisPoints: number;
  amortizationMethod: "PRICE" | "LINEAR";
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  graceDays: number;
  earlyPaymentDiscountBasisPoints: number;
}

export interface ChargeTermsDefaults {
  status: string;
  source: string;
  defaults: Partial<Record<ChargeTermsKind, SuggestedChargeTerms>>;
}

/** Mesmos limites de `validateChargeTerms` em @yatta/domain. */
const LIMITS = {
  financingMonthlyRateBasisPoints: 2_000,
  lateFeeBasisPoints: 10_000,
  lateInterestMonthlyBasisPoints: 2_000,
  graceDays: 90,
  earlyPaymentDiscountBasisPoints: 10_000,
} as const;

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function boundedInteger(value: unknown, max: number, field: string, kind: string): number {
  if (typeof value !== "number" || !Number.isSafeInteger(value) || value < 0 || value > max) {
    throw new Error(
      `business-rules: chargeTerms.suggestedDefaults.${kind}.${field} deve ser inteiro entre 0 e ${max}.`,
    );
  }
  return value;
}

function parseSuggestion(kind: string, value: unknown): SuggestedChargeTerms {
  if (!isRecord(value)) {
    throw new Error(`business-rules: chargeTerms.suggestedDefaults.${kind} deve ser um objeto.`);
  }
  const financing = boundedInteger(
    value.financingMonthlyRateBasisPoints,
    LIMITS.financingMonthlyRateBasisPoints,
    "financingMonthlyRateBasisPoints",
    kind,
  );
  const method = value.amortizationMethod ?? (financing > 0 ? "PRICE" : "LINEAR");
  if (method !== "PRICE" && method !== "LINEAR") {
    throw new Error(
      `business-rules: chargeTerms.suggestedDefaults.${kind}.amortizationMethod deve ser PRICE ou LINEAR.`,
    );
  }
  return {
    financingMonthlyRateBasisPoints: financing,
    amortizationMethod: method,
    lateFeeBasisPoints: boundedInteger(
      value.lateFeeBasisPoints,
      LIMITS.lateFeeBasisPoints,
      "lateFeeBasisPoints",
      kind,
    ),
    lateInterestMonthlyBasisPoints: boundedInteger(
      value.lateInterestMonthlyBasisPoints,
      LIMITS.lateInterestMonthlyBasisPoints,
      "lateInterestMonthlyBasisPoints",
      kind,
    ),
    graceDays: boundedInteger(value.graceDays ?? 0, LIMITS.graceDays, "graceDays", kind),
    earlyPaymentDiscountBasisPoints: boundedInteger(
      value.earlyPaymentDiscountBasisPoints ?? 0,
      LIMITS.earlyPaymentDiscountBasisPoints,
      "earlyPaymentDiscountBasisPoints",
      kind,
    ),
  };
}

/** Extrai os padrões sugeridos do arquivo de regras; `undefined` quando não há. */
export function chargeTermsDefaultsFromRules(
  rules: unknown,
  source: string,
): ChargeTermsDefaults | undefined {
  if (!isRecord(rules) || !isRecord(rules.chargeTerms)) return undefined;
  const suggested = rules.chargeTerms.suggestedDefaults;
  if (!isRecord(suggested)) return undefined;
  const defaults: ChargeTermsDefaults["defaults"] = {};
  for (const kind of CHARGE_TERMS_KINDS) {
    if (suggested[kind] !== undefined) defaults[kind] = parseSuggestion(kind, suggested[kind]);
  }
  if (Object.keys(defaults).length === 0) return undefined;
  const status = rules.chargeTerms.suggestedDefaultsStatus;
  return {
    status: typeof status === "string" ? status : "SUGGESTION",
    source,
    defaults,
  };
}

/** Copia do tenant com `metadata.chargeTermsDefaults` (sem alterar o original). */
export function withChargeTermsDefaults(
  config: TenantConfig,
  defaults: ChargeTermsDefaults | undefined,
): TenantConfig {
  if (!defaults) return config;
  return { ...config, metadata: { ...config.metadata, chargeTermsDefaults: defaults } };
}

export function businessRulesPath(slug: string): string {
  return `config/tenants/${slug}/business-rules.json`;
}

/** Lê config/tenants/<slug>/business-rules.json, se existir. */
export async function loadChargeTermsDefaults(
  slug: string,
): Promise<ChargeTermsDefaults | undefined> {
  const relative = businessRulesPath(slug);
  let raw: string;
  try {
    raw = await readFile(resolveWorkspacePath(relative), "utf8");
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code === "ENOENT") return undefined;
    throw error;
  }
  return chargeTermsDefaultsFromRules(JSON.parse(raw) as unknown, relative);
}
