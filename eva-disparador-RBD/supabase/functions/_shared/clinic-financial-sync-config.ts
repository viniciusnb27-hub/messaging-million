import type { ClinicSuspensionMode } from "./clinic-financial-plan-sync.ts";
import { clinicSuspensionMode } from "./clinic-suspension-review-store.ts";

export type ClinicFinancialSyncConfigError =
  | "clinic_financial_sync_gate_off"
  | "clinic_financial_sync_authorization_invalid"
  | "clinic_suspension_mode_invalid";

export type ClinicFinancialSyncConfig =
  | { enabled: false; error: null }
  | { enabled: true; suspension: ClinicSuspensionMode; error: null }
  | { enabled: false; error: ClinicFinancialSyncConfigError };

/**
 * Reads the EVA -> LSX financial sync settings without throwing. A bad value
 * turns only the LSX sync off (fail closed) and is reported by code; it never
 * stops the Asaas payment posting that runs in the same worker.
 */
export function readClinicFinancialSyncConfig(
  env: (name: string) => string | undefined,
  scope: { empresaId: string; productId: string },
): ClinicFinancialSyncConfig {
  if (env("EVA_CLINIC_FINANCIAL_SYNC_ENABLED")?.trim() !== "true")
    return { enabled: false, error: null };
  if (env("EVA_CLINIC_REAL_EFFECTS")?.trim() !== "1")
    return { enabled: false, error: "clinic_financial_sync_gate_off" };
  let authorization: unknown;
  try {
    authorization = JSON.parse(env("EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION") ?? "null");
  } catch {
    return { enabled: false, error: "clinic_financial_sync_authorization_invalid" };
  }
  if (
    !authorization ||
    typeof authorization !== "object" ||
    Array.isArray(authorization) ||
    (authorization as Record<string, unknown>).empresaId !== scope.empresaId ||
    (authorization as Record<string, unknown>).productId !== scope.productId ||
    (authorization as Record<string, unknown>).enabled !== true
  )
    return { enabled: false, error: "clinic_financial_sync_authorization_invalid" };
  try {
    return {
      enabled: true,
      suspension: clinicSuspensionMode(env("EVA_CLINIC_SUSPENSION_MODE")),
      error: null,
    };
  } catch {
    return { enabled: false, error: "clinic_suspension_mode_invalid" };
  }
}
