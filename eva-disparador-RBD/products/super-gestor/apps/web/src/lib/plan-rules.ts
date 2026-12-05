import { supabase } from "./supabase";

/**
 * Regras do plano (planRules) da empresa de planos (frente J3).
 *
 * Leitura: gestor.plan_billing_rules (migration 202610200010), que qualquer
 * membro ativo lê. Gravação: gestor.command_set_plan_billing_rules (migration
 * 202610200040, frente G15), só admin.full; o banco recusa multa acima de 2%
 * (CDC art. 52) e juros ou tolerância negativos.
 *
 * Valor "PENDENTE_CLIENTE" vale como não configurado: o banco usa o padrão
 * seguro de cada regra. A tela destaca esses campos.
 */

export const PENDING_CLIENT = "PENDENTE_CLIENTE";

export type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
export type JsonObject = { [key: string]: Json };

export interface PlanRulesRecord {
  rules: JsonObject;
  revision: number;
  updatedAt: string | null;
}

export interface RuleField {
  /** Caminho no planRules, por exemplo ["lateCharges", "lateFeeBasisPoints"]. */
  path: string[];
  value: Json;
}

/** Blocos de apoio que a tela não mostra para edição (continuam gravados). */
const HIDDEN_KEYS = new Set([
  "markers",
  "changelog",
  "notes",
  "questions",
  "example",
  "suggestion",
]);

export const sectionLabels: Record<string, string> = {
  pricing: "Preço e adesão",
  dependents: "Dependentes",
  waitingPeriods: "Carências",
  coverage: "Cobertura dos benefícios",
  annualAdjustment: "Reajuste anual",
  lateCharges: "Multa, juros e tolerância",
  delinquencyPolicy: "Inadimplência",
  cancellation: "Cancelamento",
  paymentOptions: "Formas de pagamento",
  commission: "Comissão",
  split: "Divisão do pagamento",
  collectionCadence: "Régua de cobrança",
};

export function isPending(value: Json): boolean {
  return value === PENDING_CLIENT;
}

function isObject(value: unknown): value is JsonObject {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/** Campos editáveis (folhas), na ordem do arquivo. Listas contam como um campo. */
export function flattenRules(rules: JsonObject): RuleField[] {
  const fields: RuleField[] = [];
  const walk = (value: Json, path: string[]) => {
    if (isObject(value)) {
      for (const [key, child] of Object.entries(value)) {
        if (HIDDEN_KEYS.has(key)) continue;
        walk(child, [...path, key]);
      }
      return;
    }
    fields.push({ path, value });
  };
  walk(rules, []);
  return fields;
}

export function countPending(rules: JsonObject): number {
  return flattenRules(rules).filter((field) => isPending(field.value)).length;
}

/** Dica de unidade pelo nome do campo. */
export function unitHint(key: string): string | undefined {
  if (/Cents$/.test(key)) return "Centavos (R$ 1,00 = 100).";
  if (/BasisPoints(Max)?$/.test(key)) return "Pontos-base (1% = 100).";
  if (/Days$/.test(key)) return "Dias.";
  if (/Months$/.test(key)) return "Meses.";
  return undefined;
}

export function valueToInput(value: Json): string {
  return typeof value === "string" ? value : JSON.stringify(value);
}

/** Texto digitado para valor: número, sim/não, lista ou texto. */
export function inputToValue(text: string): Json {
  const trimmed = text.trim();
  if (trimmed === "") return null;
  if (trimmed === PENDING_CLIENT) return PENDING_CLIENT;
  try {
    return JSON.parse(trimmed) as Json;
  } catch {
    return trimmed;
  }
}

export function setAtPath(rules: JsonObject, path: string[], value: Json): JsonObject {
  const copy = structuredClone(rules);
  let cursor: JsonObject = copy;
  path.forEach((key, index) => {
    if (index === path.length - 1) {
      cursor[key] = value;
      return;
    }
    const next = cursor[key];
    if (!isObject(next)) cursor[key] = {};
    cursor = cursor[key] as JsonObject;
  });
  return copy;
}

function getAtPath(rules: JsonObject, path: string[]): Json | undefined {
  let cursor: Json | undefined = rules;
  for (const key of path) {
    if (!isObject(cursor)) return undefined;
    cursor = cursor[key];
  }
  return cursor;
}

export const LATE_FEE_LIMIT_MESSAGE =
  "A multa por atraso não pode passar de 2% (Código de Defesa do Consumidor, art. 52). Use no máximo 200 pontos-base.";

/** Mesmas recusas do banco, antes de enviar. */
export function validatePlanRules(rules: JsonObject): string[] {
  const errors: string[] = [];
  const fee = getAtPath(rules, ["lateCharges", "lateFeeBasisPoints"]);
  if (typeof fee === "number" && (fee < 0 || fee > 200)) errors.push(LATE_FEE_LIMIT_MESSAGE);
  for (const key of ["lateInterestMonthlyBasisPoints", "graceDays"]) {
    const value = getAtPath(rules, ["lateCharges", key]);
    if (typeof value === "number" && value < 0) {
      errors.push("Juros e tolerância não podem ser negativos.");
      break;
    }
  }
  return errors;
}

/** Erro do banco em português simples. */
export function planRulesError(error: unknown): Error {
  const data = (error ?? {}) as { code?: unknown; message?: unknown };
  const code = typeof data.code === "string" ? data.code : "";
  const message =
    error instanceof Error ? error.message : typeof data.message === "string" ? data.message : "";
  if (/multa acima de 2/i.test(message)) return new Error(LATE_FEE_LIMIT_MESSAGE);
  if (/juros e toler[âa]ncia/i.test(message)) {
    return new Error("Juros e tolerância não podem ser negativos.");
  }
  if (/grande demais/i.test(message)) return new Error("As regras ficaram grandes demais.");
  if (code === "PGRST202")
    return new Error("A gravação das regras ainda não foi instalada neste banco.");
  if (code === "42501")
    return new Error("Só o administrador da empresa altera as regras do plano.");
  return new Error("Não foi possível salvar as regras do plano. Tente de novo.");
}

export async function loadPlanRules(organizationId: string): Promise<PlanRulesRecord | null> {
  const response = (await supabase
    .from("plan_billing_rules")
    .select("rules, revision, updated_at")
    .eq("organization_id", organizationId)
    .maybeSingle()) as { data: Record<string, unknown> | null; error: unknown };
  if (response.error) throw new Error("Não foi possível carregar as regras do plano.");
  if (!response.data) return null;
  return {
    rules: isObject(response.data.rules) ? response.data.rules : {},
    revision: Number(response.data.revision ?? 1),
    updatedAt: typeof response.data.updated_at === "string" ? response.data.updated_at : null,
  };
}

export async function savePlanRules(input: {
  organizationId: string;
  rules: JsonObject;
  applyLateTermsToPendingAgreements: boolean;
}): Promise<{ revision: number; agreementsSynced: number }> {
  const response = (await supabase.rpc("command_set_plan_billing_rules", {
    input: {
      organizationId: input.organizationId,
      rules: input.rules,
      applyLateTermsToPendingAgreements: input.applyLateTermsToPendingAgreements,
    },
  })) as { data: unknown; error: unknown };
  if (response.error) throw planRulesError(response.error);
  const data = isObject(response.data) ? response.data : {};
  return {
    revision: Number(data.revision ?? 0),
    agreementsSynced: Number(data.agreementsSynced ?? 0),
  };
}
