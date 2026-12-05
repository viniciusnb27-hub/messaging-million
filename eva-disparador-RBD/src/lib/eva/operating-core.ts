import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("eva_operating_rpc_failed");

export type EvaOperatingRecord = {
  id: string;
  empresa_id: string;
  product_id?: string | null;
  domain: string;
  record_type: string;
  title: string;
  status: string;
  owner_user_id?: string | null;
  customer_id?: string | null;
  amount_cents?: number | null;
  due_at?: string | null;
  metadata?: Record<string, unknown>;
  version: number;
  updated_at: string;
};

export type EvaActionItem = {
  id: string;
  title: string;
  priority: "LOW" | "NORMAL" | "HIGH" | "CRITICAL";
  status: "OPEN" | "IN_PROGRESS" | "BLOCKED" | "DONE" | "DISMISSED";
  due_at?: string | null;
  owner_user_id?: string | null;
  source_domain: string;
  source_type: string;
  source_id?: string | null;
  metadata?: Record<string, unknown>;
};

export type EvaEvent = {
  id: string;
  event_type: string;
  aggregate_type: string;
  aggregate_id?: string | null;
  reason_code?: string | null;
  payload?: Record<string, unknown>;
  occurred_at: string;
};

export type EvaWorkspaceSnapshot = {
  workspace: string;
  domain: string;
  requiredCapability: string;
  records: EvaOperatingRecord[];
  actions: EvaActionItem[];
  events: EvaEvent[];
  externalEffects: false;
  generatedAt: string;
};

export type EvaCommandResponse = {
  command?: {
    id?: string;
    status?: string;
    command_type?: string;
    aggregate_id?: string | null;
    result?: Record<string, unknown> | null;
  };
  result?: Record<string, unknown>;
  replayed?: boolean;
  requiresHumanApproval?: boolean;
  externalEffects: false;
};

export type EvaCustomer360 = {
  customer: Record<string, unknown>;
  aliases: Array<Record<string, unknown>>;
  timeline: EvaEvent[];
  relatedRecords: EvaOperatingRecord[];
  externalEffects: false;
};

export type EvaProduct = {
  id: string;
  code: string;
  name: string;
  status: "planned" | "active" | "suspended" | "retired";
  sales_enabled?: boolean;
  billing_enabled?: boolean;
  academy_enabled?: boolean;
  metadata?: Record<string, unknown> | null;
};

export function useEvaOperatingWorkspace(empresaId?: string | null, workspace?: string | null) {
  return useQuery({
    queryKey: ["eva-operating-workspace", empresaId, workspace],
    enabled: Boolean(empresaId && workspace),
    staleTime: 15_000,
    queryFn: () =>
      rpc<EvaWorkspaceSnapshot>("eva_operating_workspace_snapshot", {
        p_empresa_id: empresaId,
        p_workspace: workspace,
        p_limit: 150,
      }),
  });
}

export function useEvaCustomer360(empresaId?: string | null, customerId?: string | null) {
  return useQuery<EvaCustomer360>({
    queryKey: ["eva-customer-360", empresaId, customerId],
    enabled: Boolean(empresaId && customerId),
    staleTime: 15_000,
    queryFn: () =>
      rpc<EvaCustomer360>("eva_customer_360", {
        p_empresa_id: empresaId,
        p_customer_id: customerId,
      }),
  });
}

export type EvaFicha360Item = {
  at: string;
  kind: string;
  title: string;
  status?: string | null;
  amountCents?: number | null;
  refId?: string | null;
  detail?: string | null;
};

export type EvaFicha360 = {
  customer: { id: string; name: string; lifecycleStatus?: string | null };
  identities: Array<{ kind: string; value: string; verified: boolean }>;
  summary: Record<string, number | string | null>;
  timeline: EvaFicha360Item[];
};

export function useEvaCustomerFicha360(
  empresaId?: string | null,
  leadId?: string | null,
  enabled = true,
) {
  return useQuery<EvaFicha360>({
    queryKey: ["eva-customer-ficha360", empresaId, leadId],
    enabled: Boolean(enabled && empresaId && leadId),
    staleTime: 15_000,
    queryFn: () =>
      rpc<EvaFicha360>("eva_customer_ficha360", {
        p_empresa_id: empresaId,
        p_lead_id: leadId,
      }),
  });
}

export type EvaLeadDuplicate = {
  id: string;
  matchKind: "phone" | "cpf";
  detectedAt: string;
  leadA: { id: string; name: string };
  leadB: { id: string; name: string };
};

export function useEvaLeadDuplicates(empresaId?: string | null, leadId?: string | null) {
  return useQuery<EvaLeadDuplicate[]>({
    queryKey: ["eva-lead-duplicates", empresaId, leadId],
    enabled: Boolean(empresaId && leadId),
    staleTime: 30_000,
    queryFn: () =>
      rpc<EvaLeadDuplicate[]>("eva_lead_duplicates_list", {
        p_empresa_id: empresaId,
        p_lead_id: leadId,
      }),
  });
}

export function useEvaLeadDuplicateDismiss(empresaId?: string | null) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: (suggestionId: string) =>
      rpc<{ dismissed: boolean }>("eva_lead_duplicate_dismiss", {
        p_empresa_id: empresaId,
        p_suggestion_id: suggestionId,
      }),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: ["eva-lead-duplicates"] }),
  });
}

export function useEvaCommand(empresaId?: string | null, workspace?: string | null) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: {
      commandType: string;
      aggregateType: string;
      aggregateId?: string | null;
      productId?: string | null;
      title?: string;
      status?: string;
      ownerUserId?: string | null;
      customerId?: string | null;
      amountCents?: number | null;
      dueAt?: string | null;
      metadata?: Record<string, unknown>;
      reasonCode?: string;
      idempotencyKey?: string;
      dryRun?: boolean;
    }) => {
      if (!empresaId) throw new Error("Empresa não selecionada.");
      return rpc<EvaCommandResponse>("eva_command_submit", {
        p_empresa_id: empresaId,
        p_command_type: input.commandType,
        p_aggregate_type: input.aggregateType,
        p_aggregate_id: input.aggregateId ?? null,
        p_product_id: input.productId ?? null,
        p_payload: {
          title: input.title,
          status: input.status,
          ownerUserId: input.ownerUserId,
          customerId: input.customerId,
          amountCents: input.amountCents,
          dueAt: input.dueAt,
          metadata: input.metadata ?? {},
        },
        p_reason_code: input.reasonCode ?? "USER_REQUEST",
        p_idempotency_key: input.idempotencyKey ?? crypto.randomUUID(),
        p_dry_run: input.dryRun ?? false,
      });
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({
        queryKey: ["eva-operating-workspace", empresaId, workspace],
      });
    },
  });
}

export function useEvaCommandApproval(empresaId?: string | null, workspace?: string | null) {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: ({ commandId, reason }: { commandId: string; reason: string }) =>
      rpc<EvaCommandResponse>("eva_command_approve", {
        p_command_id: commandId,
        p_reason: reason,
      }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({
        queryKey: ["eva-operating-workspace", empresaId, workspace],
      });
    },
  });
}

export function fetchEvaProductByCode(code: string) {
  return rpc<EvaProduct | null>("eva_product_by_code", { p_code: code });
}
