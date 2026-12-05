import type { AmortizationMethod, ChargeTerms } from "@yatta/domain";
import { recordDemoOperation } from "../data/demo-operations-store";
import { gestorFunction } from "./edge-functions";
import { env } from "./env";
import { supabase } from "./supabase";

export type AssetOperationAction =
  | "upsert-counterparty"
  | "create-vehicle"
  | "create-property"
  | "create-vehicle-sale"
  | "create-property-lease"
  | "create-property-lease-bundle"
  | "create-vehicle-rental"
  | "create-charge"
  | "activate-agreement"
  | "terminate-agreement"
  | "update-mileage"
  | "add-expense";

/**
 * Campos de juros e taxas aceitos pela Edge Function `asset-operations` nas ações
 * `create-vehicle-sale`, `create-vehicle-rental`, `create-property-lease`,
 * `create-property-lease-bundle` e `create-charge` (docs/28, seção 2).
 */
export interface ChargeTermsPayload {
  financingMonthlyRateBasisPoints: number;
  amortizationMethod: AmortizationMethod;
  lateFeeBasisPoints: number;
  lateInterestMonthlyBasisPoints: number;
  graceDays: number;
  earlyPaymentDiscountBasisPoints: number;
}

export function chargeTermsPayload(terms: ChargeTerms): ChargeTermsPayload {
  return {
    financingMonthlyRateBasisPoints: terms.financingMonthlyRateBasisPoints,
    amortizationMethod: terms.amortizationMethod,
    lateFeeBasisPoints: terms.lateFeeBasisPoints,
    lateInterestMonthlyBasisPoints: terms.lateInterestMonthlyBasisPoints,
    graceDays: terms.graceDays,
    earlyPaymentDiscountBasisPoints: terms.earlyPaymentDiscountBasisPoints,
  };
}

function stringValue(value: unknown): string | undefined {
  return typeof value === "string" ? value : undefined;
}

function asError(value: unknown): Error {
  return value instanceof Error
    ? value
    : new Error(stringValue(value) ?? "Operação não disponível.");
}

export async function invokeAssetOperation<T>(
  action: AssetOperationAction,
  tenantSlug: string,
  payload: Record<string, unknown>,
): Promise<T> {
  if (env.useMocks) {
    await new Promise((resolve) => window.setTimeout(resolve, 250));
    // Guarda em memória para as listas mostrarem o item novo na mesma sessão.
    const created = recordDemoOperation(action, payload);
    return {
      ok: true,
      result: {
        ...created,
        action,
        demo: true,
      },
    } as T;
  }

  const response = await supabase.functions.invoke(gestorFunction("asset-operations"), {
    body: {
      action,
      tenantSlug,
      idempotencyKey: stringValue(payload.idempotencyKey) ?? crypto.randomUUID(),
      ...payload,
    },
  });

  const error: unknown = response.error;
  if (error) throw asError(error);
  const data: unknown = response.data;
  return data as T;
}

export function currencyToCents(value: string): string {
  const normalized = value
    .trim()
    .replace(/\s/g, "")
    .replace(/^R\$/i, "")
    .replace(/\./g, "")
    .replace(",", ".");

  if (!normalized || !/^\d+(?:\.\d{1,2})?$/.test(normalized)) {
    throw new Error("Valor monetário inválido.");
  }

  const [integer, decimals = ""] = normalized.split(".");
  return (BigInt(integer ?? "0") * 100n + BigInt(decimals.padEnd(2, "0"))).toString();
}

/**
 * Ativos que podem entrar em um novo contrato. Venda e locação só aceitam o
 * ativo disponível (status AVAILABLE): vendido, locado, reservado ou em
 * manutenção ficam de fora.
 */
export function filterAgreementAssets<T extends { type: string; status: string }>(
  assets: readonly T[],
  options: { vehiclesOnly?: boolean; propertiesOnly?: boolean; availableOnly?: boolean },
): T[] {
  return assets.filter(
    (asset) =>
      (options.vehiclesOnly
        ? asset.type === "VEHICLE"
        : options.propertiesOnly
          ? asset.type === "PROPERTY"
          : true) &&
      (!options.availableOnly || asset.status === "AVAILABLE"),
  );
}

/** Valor em centavos para o formato do campo de preço ("74.900,00"). */
export function centsToCurrencyInput(cents: bigint): string {
  const negative = cents < 0n;
  const absolute = negative ? -cents : cents;
  const integer = (absolute / 100n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${negative ? "-" : ""}${integer},${(absolute % 100n).toString().padStart(2, "0")}`;
}
