import type { ClinicSuspensionMode } from "./clinic-financial-plan-sync.ts";
import type {
  ClinicFinancialSyncWorkerDeps,
  ClinicSuspensionReview,
} from "./clinic-financial-sync-worker.ts";

// C-Level already reads public.eva_data_quality_issues (executive.read RLS);
// the service role writes it. One OPEN row per reconciliation and issue code.
const TABLE = "eva_data_quality_issues";
const ENTITY_TYPE = "clinic.financial_reconciliation";

type QueryResult = { error: unknown };
type Filter = PromiseLike<QueryResult> & { eq(column: string, value: string): Filter };
type IssueTable = {
  upsert(
    row: Record<string, unknown>,
    options: { onConflict: string; ignoreDuplicates: boolean },
  ): PromiseLike<QueryResult>;
  update(values: Record<string, unknown>): Filter;
};
export type IssueClient = { from(table: string): unknown };

/** Fail-closed parse of EVA_CLINIC_SUSPENSION_MODE; unset keeps the provider toggle. */
export function clinicSuspensionMode(value: string | undefined): ClinicSuspensionMode {
  const mode = value?.trim() || "provider_toggle";
  if (mode !== "provider_toggle" && mode !== "manual_review")
    throw new Error("clinic_suspension_mode_invalid");
  return mode;
}

const ACTION: Record<ClinicSuspensionReview["issueCode"], string> = {
  lsx_suspension_forbidden:
    "LSX recusou a inativação (403). Inativar o paciente no painel LSX e conferir a permissão 'Permitir que a clínica inative pacientes'.",
  lsx_reactivation_forbidden:
    "LSX recusou a reativação (403) de um paciente pagante. Reativar no painel LSX e conferir a permissão.",
  lsx_suspension_manual_review:
    "Modo revisão manual: paciente sem pagamento continua ATIVO na LSX. Inativar no painel LSX.",
};

export function createClinicSuspensionReviewStore(
  client: IssueClient,
  now: () => Date = () => new Date(),
): NonNullable<ClinicFinancialSyncWorkerDeps["suspensionReviews"]> {
  const table = () => client.from(TABLE) as IssueTable;
  return {
    async open(review) {
      const { error } = await table().upsert(
        {
          empresa_id: review.empresaId,
          product_id: review.productId,
          entity_type: ENTITY_TYPE,
          entity_id: review.syncId,
          issue_code: review.issueCode,
          severity: review.issueCode === "lsx_suspension_manual_review" ? "ERROR" : "BLOCKING",
          status: "OPEN",
          // Identifiers only: no CPF, name, e-mail or phone.
          evidence: {
            clientId: review.clientId,
            providerPatientId: review.providerPatientId,
            financialStatus: review.financialStatus,
            financialVersion: review.financialVersion,
            suspensionMode: review.suspensionMode,
            action: ACTION[review.issueCode],
            externalEffects: false,
          },
        },
        {
          onConflict: "empresa_id,entity_type,entity_id,issue_code,status",
          ignoreDuplicates: true,
        },
      );
      if (error) throw new Error("clinic_suspension_review_open_failed");
    },
    async resolve(review) {
      const { error } = await table()
        .update({ status: "RESOLVED", resolved_at: now().toISOString() })
        .eq("empresa_id", review.empresaId)
        .eq("entity_type", ENTITY_TYPE)
        .eq("entity_id", review.syncId)
        .eq("status", "OPEN");
      if (error) throw new Error("clinic_suspension_review_resolve_failed");
    },
  };
}
