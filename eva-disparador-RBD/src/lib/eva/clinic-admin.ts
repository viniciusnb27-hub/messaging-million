import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { createRpcCaller } from "@/lib/eva/rpc";
import { describeError } from "@/lib/eva/conversation-errors";
import { checkDependentContact, dependentContactMessage } from "@/lib/dependent-contact";
import { fetchDiretoriaAtencao } from "@/lib/eva/diretoria-atencao";
import { parseClinicUsage } from "@/lib/eva/clinic-owner-panel";
import { summarizeDevices, type DeviceRow } from "@/lib/eva/device-summary";

const rpc = createRpcCaller("eva_clinic_admin_rpc_failed");

type ClinicAdminSnapshot = {
  product: { id: string; code: string; name: string; status: string };
  productId: string;
  config: {
    id: string;
    provider_key: string;
    default_agent_id?: string | null;
    base_url?: string | null;
    enabled: boolean;
    effect_mode: "OFF" | "SHADOW" | "ACTIVE";
    updated_at: string;
  } | null;
  requests: Array<{
    id: string;
    beneficiary_client_id: string;
    responsible_client_id?: string | null;
    requested_specialty: string;
    requested_date: string;
    requested_time: string;
    status: string;
    provider_key: string;
    provider_reference?: string | null;
    appointment_id?: string | null;
    updated_at: string;
  }>;
  relationships: Array<{
    id: string;
    responsible_client_id: string;
    beneficiary_client_id: string;
    relationship_type: string;
    status: string;
    valid_from: string;
    valid_until?: string | null;
    updated_at: string;
  }>;
  entitlements: Array<{
    id: string;
    client_id: string;
    entitlement_type: string;
    status: string;
    remaining_uses?: number | null;
    valid_from: string;
    valid_until?: string | null;
    source_ref?: string | null;
    updated_at: string;
  }>;
  externalEffects: false;
};

export type ClinicReadiness = {
  ok: boolean;
  config: { present: boolean; enabled: boolean; effectMode: string | null };
  credentialConfigured: boolean;
  agentScopeValid: boolean;
  realEffectsEnabled: boolean;
  // EVA -> LSX sync settings, read the same way as the inbox worker.
  financialSync?: { enabled: boolean; error: string | null };
  approvedReturnOrigin: boolean;
  providerBaseApproved: boolean;
  externalEffects: false;
};

export function useClinicAdmin(empresaId?: string | null) {
  const queryClient = useQueryClient();
  const onboarding = useQuery({
    queryKey: ["eva-clinic-onboarding", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    queryFn: () =>
      rpc<{
        authLinkedClients: number;
        verifiedProviderBindings: number;
        identityReadyClients: number;
        externalEffects: false;
      }>("eva_clinic_onboarding_summary", { p_empresa_id: empresaId }),
  });
  const readiness = useQuery({
    queryKey: ["eva-clinic-readiness", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    queryFn: async () => {
      const { data, error } = await supabase.functions.invoke<ClinicReadiness>(
        "eva-clinic-readiness",
        {
          body: { empresa_id: empresaId },
        },
      );
      if (error || data?.ok !== true || data.externalEffects !== false)
        throw new Error("Não foi possível verificar a prontidão clínica.");
      return data;
    },
  });
  // "Uso da clínica" no mês: só contagens; o banco só responde à Diretoria/administração.
  const usage = useQuery({
    queryKey: ["eva-clinic-uso-mes", empresaId],
    enabled: Boolean(empresaId),
    retry: false,
    queryFn: async () =>
      parseClinicUsage(await rpc("eva_clinic_uso_mes", { p_empresa: empresaId })),
  });
  // Mesma chave do Cockpit: uma só leitura serve as telas (contratos em atraso).
  const atencao = useQuery({
    queryKey: ["eva-diretoria-atencao", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchDiretoriaAtencao(empresaId as string),
  });
  // Chips da empresa = dispositivos atribuídos a ela, a mesma conta do Cockpit.
  const devices = useQuery({
    queryKey: ["eva-clinic-chips", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: async () => {
      const table = supabase as unknown as {
        from(name: string): {
          select(columns: string): {
            eq(
              column: string,
              value: string,
            ): {
              is(column: string, value: null): PromiseLike<{ data: unknown; error: unknown }>;
            };
            in(column: string, values: string[]): PromiseLike<{ data: unknown; error: unknown }>;
          };
        };
      };
      const assigned = await table
        .from("device_empresa_assignments")
        .select("device_id")
        .eq("empresa_id", empresaId as string)
        .is("released_at", null);
      if (assigned.error) throw assigned.error;
      const ids = ((assigned.data ?? []) as Array<{ device_id: string }>).map((r) => r.device_id);
      if (!ids.length) return summarizeDevices([]);
      const { data, error } = await table
        .from("devices")
        .select("id, status, failure_streak, circuit_open_until")
        .in("id", ids);
      if (error) throw error;
      return summarizeDevices((data ?? []) as DeviceRow[]);
    },
  });
  const query = useQuery({
    queryKey: ["eva-clinic-admin", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () =>
      rpc<ClinicAdminSnapshot>("eva_clinic_admin_snapshot", {
        p_empresa_id: empresaId,
        p_product_code: "MOBIMEDICAL",
      }),
  });

  const invalidate = () =>
    Promise.all([
      queryClient.invalidateQueries({ queryKey: ["eva-clinic-admin", empresaId] }),
      queryClient.invalidateQueries({ queryKey: ["eva-clinic-readiness", empresaId] }),
    ]);

  const upsertRelationship = useMutation({
    mutationFn: async (input: {
      productId: string;
      responsibleClientId: string;
      beneficiaryClientId: string;
      relationshipType: "PAYER" | "DEPENDENT" | "BENEFICIARY" | "GUARDIAN";
      /** Dependente exige CPF válido e celular (pode ser o do titular). */
      dependentCpf?: string;
      dependentPhone?: string;
    }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      let contact: { cpf: string; phone: string } | null = null;
      if (input.relationshipType === "DEPENDENT") {
        const checked = checkDependentContact(input.dependentCpf ?? "", input.dependentPhone ?? "");
        if (!checked.ok) throw new Error(checked.code);
        contact = checked;
      }
      return rpc("eva_clinic_relationship_upsert", {
        p_empresa_id: empresaId,
        p_product_id: input.productId,
        p_responsible_client_id: input.responsibleClientId,
        p_beneficiary_client_id: input.beneficiaryClientId,
        p_relationship_type: input.relationshipType,
        p_status: "ACTIVE",
        p_valid_until: null,
        p_metadata: {},
        p_id: null,
        ...(contact ? { p_dependent_cpf: contact.cpf, p_dependent_phone: contact.phone } : {}),
      });
    },
    onSuccess: invalidate,
    onError: (error: unknown) =>
      toast.error(
        dependentContactMessage(error instanceof Error ? error.message : null) ??
          describeError(error, "Não foi possível salvar. Confira os dados e tente de novo."),
      ),
  });

  const upsertEntitlement = useMutation({
    mutationFn: async (input: { productId: string; clientId: string; entitlementType: string }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      return rpc("eva_clinic_entitlement_upsert", {
        p_empresa_id: empresaId,
        p_product_id: input.productId,
        p_client_id: input.clientId,
        p_entitlement_type: input.entitlementType,
        p_status: "ACTIVE",
        p_remaining_uses: null,
        p_valid_until: null,
        p_source_ref: "EVA_CLINIC_ADMIN",
        p_metadata: {},
        p_id: null,
      });
    },
    onSuccess: invalidate,
    onError: (error: unknown) =>
      toast.error(
        describeError(error, "Não foi possível salvar. Confira os dados e tente de novo."),
      ),
  });

  const configureProvider = useMutation({
    mutationFn: async (input: {
      productId: string;
      defaultAgentId: string;
      baseUrl: string;
      enabled: boolean;
      effectMode: "OFF" | "SHADOW" | "ACTIVE";
      reason: string;
    }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      return rpc("eva_clinic_product_config_upsert", {
        p_empresa_id: empresaId,
        p_product_id: input.productId,
        p_provider_key: "MOBIMEDICAL",
        p_default_agent_id: input.defaultAgentId || null,
        p_base_url: input.baseUrl || null,
        p_enabled: input.enabled,
        p_effect_mode: input.effectMode,
        p_reason: input.reason,
      });
    },
    onSuccess: invalidate,
    onError: (error: unknown) =>
      toast.error(
        describeError(error, "Não foi possível salvar. Confira os dados e tente de novo."),
      ),
  });

  return {
    query,
    readiness,
    onboarding,
    usage,
    atencao,
    devices,
    upsertRelationship,
    upsertEntitlement,
    configureProvider,
  };
}
