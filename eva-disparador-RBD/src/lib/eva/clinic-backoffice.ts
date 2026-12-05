import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

/**
 * Clínica (backoffice MobiMedical, só leitura). Formas definidas em
 * `docs/clinica-gestao/CONTRATO.md`; mudar aqui é mudar o contrato.
 */
// Estas RPCs ainda não estão em produção, então não entram no catálogo gerado (rpc-types.ts).
// Quando entrarem, tirar este cast.
const rpc = createRpcCaller("eva_clinic_backoffice_rpc_failed") as unknown as <T>(
  name: string,
  args: Record<string, unknown>,
) => Promise<T>;

export const FLAG_CLINIC_BACKOFFICE = "eva.clinic_backoffice";
export const CLINIC_BACKOFFICE_FORBIDDEN = "CLINIC-BACKOFFICE-403";

export type ClinicPendencySeverity = "critical" | "high" | "medium";

export type ClinicPendency = {
  id: string;
  code: string;
  title: string;
  severity: ClinicPendencySeverity;
  client_id: string | null;
  client_label: string | null;
  amount_cents: number | null;
  opened_at: string;
  age_hours: number;
  action_href: string | null;
};

export type ClinicPendencies = {
  generated_at: string;
  total: number;
  by_severity: Record<ClinicPendencySeverity, number>;
  items: ClinicPendency[];
};

export type ClinicPatient = {
  client_id: string;
  name: string;
  cpf_masked: string | null;
  status: string;
  plan_label: string | null;
  role: "TITULAR" | "DEPENDENTE" | null;
  holder_client_id: string | null;
  dependents_count: number;
  lsx_linked: boolean;
  last_consultation_at: string | null;
  paid_until: string | null;
};

export type ClinicPatients = {
  generated_at: string;
  total: number;
  counts: Record<string, number>;
  items: ClinicPatient[];
};

export type ClinicConsultationKind = "PA" | "AGENDADA" | "SESSAO" | "PAGA";

export type ClinicConsultationStatus =
  | "requested"
  | "confirmed"
  | "cancelled"
  | "unknown"
  | "failed";

export type ClinicConsultation = {
  id: string;
  kind: ClinicConsultationKind;
  specialty: string | null;
  client_id: string | null;
  client_label: string | null;
  scheduled_for: string | null;
  status: ClinicConsultationStatus;
  created_at: string;
};

export type ClinicConsultations = {
  generated_at: string;
  total: number;
  summary: {
    requested: number;
    confirmed: number;
    cancelled: number;
    unknown: number;
    failed: number;
  };
  items: ClinicConsultation[];
};

export type ClinicJobHealth = { pending: number; failed: number };

export type ClinicLsxHealth = {
  generated_at: string;
  import: {
    last_run_at: string | null;
    status: string | null;
    imported: number | null;
    pending: number | null;
    failed: number | null;
  } | null;
  profile_mirror: ClinicJobHealth | null;
  cadastro: ClinicJobHealth | null;
  courtesy: ClinicJobHealth | null;
  financial_syncs: { unknown: number; oldest_unknown_at: string | null } | null;
  duplicates: number | null;
  last_webhook_at: string | null;
};

export type ClinicPatientsQuery = {
  search?: string;
  status?: string;
  limit?: number;
  offset?: number;
};

export type ClinicConsultationsQuery = {
  status?: string;
  days?: number;
  limit?: number;
  offset?: number;
};

export function isClinicBackofficeForbidden(error: unknown) {
  return error instanceof Error && error.message.includes(CLINIC_BACKOFFICE_FORBIDDEN);
}

export function useClinicPendencies(empresaId?: string | null) {
  return useQuery({
    queryKey: ["clinic-backoffice", "pendencies", empresaId ?? null],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: () =>
      rpc<ClinicPendencies>("eva_clinic_backoffice_pendencies", { p_empresa: empresaId }),
  });
}

export function useClinicPatients(empresaId?: string | null, query: ClinicPatientsQuery = {}) {
  return useQuery({
    queryKey: ["clinic-backoffice", "patients", empresaId ?? null, query],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    placeholderData: keepPreviousData,
    queryFn: () =>
      rpc<ClinicPatients>("eva_clinic_backoffice_patients", {
        p_empresa: empresaId,
        p_search: query.search?.trim() || null,
        p_status: query.status ?? null,
        p_limit: query.limit ?? 50,
        p_offset: query.offset ?? 0,
      }),
  });
}

export function useClinicConsultations(
  empresaId?: string | null,
  query: ClinicConsultationsQuery = {},
) {
  return useQuery({
    queryKey: ["clinic-backoffice", "consultations", empresaId ?? null, query],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    placeholderData: keepPreviousData,
    queryFn: () =>
      rpc<ClinicConsultations>("eva_clinic_backoffice_consultations", {
        p_empresa: empresaId,
        p_status: query.status ?? null,
        p_days: query.days ?? 30,
        p_limit: query.limit ?? 50,
        p_offset: query.offset ?? 0,
      }),
  });
}

export function useClinicLsxHealth(empresaId?: string | null) {
  return useQuery({
    queryKey: ["clinic-backoffice", "lsx-health", empresaId ?? null],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: () =>
      rpc<ClinicLsxHealth>("eva_clinic_backoffice_lsx_health", { p_empresa: empresaId }),
  });
}
