import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/integrations/supabase/client";
import { describeError } from "@/lib/eva/conversation-errors";
import { createRpcCaller } from "@/lib/eva/rpc";

const rpc = createRpcCaller("eva_revenda_rpc_failed");

export type RevendaManagementItem = {
  id: string;
  name: string;
  code: string;
  active: boolean;
  leaderUserId: string | null;
  leaderName: string | null;
  teamId: string | null;
  salesReady: boolean;
  /** "mobimedical_revenda_20261004" once the unit runs on the reseller rules. */
  commercialModel?: string | null;
  sellerCount: number;
  customerCount: number;
};

export type RevendaManagementSummary = { revendas: RevendaManagementItem[] };

export type RevendaWorkspace = {
  unit: { id: string; name: string; code: string; salesReady: boolean };
  teams: Array<{ id: string; name: string }>;
  sellers: Array<{
    userId: string;
    name: string;
    active: boolean;
    salaryCents: number | null;
  }>;
  leads: Array<{
    id: string;
    name: string;
    status: string;
    sellerUserId: string | null;
  }>;
  customers: Array<{ id: string; name: string; activeContracts: number }>;
  plans: Array<{
    planCode: string;
    amountCents: number;
    totalLives: number;
    approvalVersion: string;
  }>;
  /** The 30% share stays withheld until the NF/LSX basis is verified. */
  shareBasisStatus: string;
  products: Array<{
    code: string;
    name: string;
    status: "enabled" | "coming_soon";
  }>;
};

export type CreateRevendaInput = {
  empresaId: string;
  name: string;
  code: string;
  leaderUserId: string;
  reason: string;
  idempotencyKey: string;
};

export type CreateRevendaResult = { businessUnitId: string; teamId: string };

export type RevendaCommissionPreview = {
  businessUnitId: string | null;
  periodMonth: string;
  mode: "preview";
  externalEffects: false;
  sellers: Array<{
    sellerUserId: string;
    monthlyProductionCents: number;
    thresholdCents: number;
    excessCents: number;
    totalCommissionCents: number;
    contracts: Array<{
      id: string;
      firstPaymentAt: string;
      billingMode: "monthly" | "annual_upfront";
      productionCents: number;
      excessCents: number;
      commissionCents: number;
      installmentAmountsCents: number[];
    }>;
  }>;
};

export function useRevendaManagement(empresaId?: string | null) {
  return useQuery({
    queryKey: ["eva-revenda-management", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<RevendaManagementSummary>("eva_revenda_management_summary", {
        p_empresa_id: empresaId,
      });
      if (!result || !Array.isArray(result.revendas)) {
        throw new Error("Resposta inválida ao consultar revendas desta empresa.");
      }
      return result;
    },
  });
}

export function useRevendaWorkspace(
  empresaId?: string | null,
  businessUnitId?: string | null,
  periodMonth?: string | null,
) {
  return useQuery({
    queryKey: ["eva-revenda-workspace", empresaId, businessUnitId ?? null, periodMonth ?? null],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<RevendaWorkspace>("eva_revenda_workspace", {
        p_empresa_id: empresaId,
        p_business_unit_id: businessUnitId ?? null,
        p_period_month: periodMonth ?? null,
      });
      if (
        !result ||
        !result.unit ||
        !Array.isArray(result.teams) ||
        !Array.isArray(result.sellers) ||
        !Array.isArray(result.leads) ||
        !Array.isArray(result.customers) ||
        !Array.isArray(result.plans) ||
        typeof result.shareBasisStatus !== "string" ||
        !Array.isArray(result.products)
      ) {
        throw new Error("Resposta inválida ao consultar o espaço da revenda.");
      }
      return result;
    },
  });
}

export function useRevendaCommissionPreview(
  empresaId?: string | null,
  businessUnitId?: string | null,
  periodMonth?: string | null,
) {
  return useQuery({
    queryKey: ["eva-revenda-commission-preview", empresaId, businessUnitId, periodMonth ?? null],
    enabled: Boolean(empresaId && businessUnitId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId || !businessUnitId) throw new Error("escopo_da_revenda_obrigatorio");
      const { data, error } = await supabase.functions.invoke<RevendaCommissionPreview>(
        "eva-revenda-commission-preview",
        {
          body: {
            empresa_id: empresaId,
            business_unit_id: businessUnitId,
            ...(periodMonth ? { period_month: periodMonth } : {}),
          },
        },
      );
      if (error) {
        let message = error.message || "Não foi possível consultar a prévia de comissão.";
        const context = "context" in error ? error.context : null;
        if (context instanceof Response) {
          try {
            const payload = await context.clone().json();
            const apiMessage = payload?.error?.message;
            if (typeof apiMessage === "string" && apiMessage.trim()) message = apiMessage;
          } catch {
            // Keep the Functions client message when the API response has no JSON body.
          }
        }
        throw new Error(message);
      }
      if (
        !data ||
        data.mode !== "preview" ||
        data.externalEffects !== false ||
        !Array.isArray(data.sellers) ||
        typeof data.periodMonth !== "string"
      ) {
        throw new Error("A prévia de comissão retornou uma resposta vazia ou inválida.");
      }
      return data;
    },
  });
}

export function useCreateRevenda() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: CreateRevendaInput) => {
      const result = await rpc<CreateRevendaResult>("eva_revenda_create", {
        p_empresa_id: input.empresaId,
        p_name: input.name,
        p_code: input.code,
        p_leader_user_id: input.leaderUserId,
        p_reason: input.reason,
        p_idempotency_key: input.idempotencyKey,
      });
      if (!result?.businessUnitId || !result.teamId) {
        throw new Error("A confirmação da criação da revenda não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["eva-revenda-management", input.empresaId] }),
        queryClient.invalidateQueries({ queryKey: ["eva-revenda-workspace", input.empresaId] }),
      ]);
    },
  });
}

export type SetRevendaSalesReadyInput = {
  empresaId: string;
  businessUnitId: string;
  salesReady: boolean;
  reason: string;
  idempotencyKey: string;
};

export function useSetRevendaSalesReady() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: SetRevendaSalesReadyInput) => {
      const result = await rpc<{ businessUnitId: string; salesReady: boolean }>(
        "eva_revenda_set_sales_ready",
        {
          p_empresa_id: input.empresaId,
          p_business_unit_id: input.businessUnitId,
          p_sales_ready: input.salesReady,
          p_reason: input.reason,
          p_idempotency_key: input.idempotencyKey,
        },
      );
      if (result?.businessUnitId !== input.businessUnitId) {
        throw new Error("A confirmação da liberação de vendas não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["eva-revenda-management", input.empresaId] }),
        queryClient.invalidateQueries({ queryKey: ["eva-revenda-workspace", input.empresaId] }),
      ]);
    },
  });
}

export type FranchiseLsxReference = {
  id: string;
  version: string;
  tierCode: string;
  minLives: number;
  maxLives: number | null;
  costPerLifeCents: number;
  effectiveFrom: string;
  effectiveUntil: string | null;
};

export function useFranchiseLsxReferences(empresaId?: string | null) {
  return useQuery({
    queryKey: ["eva-franchise-lsx-references", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<{ references: FranchiseLsxReference[] }>(
        "eva_franchise_lsx_references",
        { p_empresa_id: empresaId },
      );
      if (!result || !Array.isArray(result.references)) {
        throw new Error("Resposta inválida ao consultar a referência LSX.");
      }
      return result.references;
    },
  });
}

export type RegisterLsxReferenceInput = {
  empresaId: string;
  version: string;
  tierCode: string;
  minLives: number;
  maxLives: number | null;
  costPerLifeCents: number;
  effectiveFrom: string;
  reason: string;
  idempotencyKey: string;
};

export function useRegisterFranchiseLsxReference() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: RegisterLsxReferenceInput) => {
      const result = await rpc<{ referenceId: string }>("eva_franchise_lsx_reference_register", {
        p_empresa_id: input.empresaId,
        p_version: input.version,
        p_tier_code: input.tierCode,
        p_min_lives: input.minLives,
        p_max_lives: input.maxLives,
        p_cost_per_life_cents: input.costPerLifeCents,
        p_effective_from: input.effectiveFrom,
        p_reason: input.reason,
        p_idempotency_key: input.idempotencyKey,
      });
      if (!result?.referenceId) {
        throw new Error("A confirmação do registro da referência LSX não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await queryClient.invalidateQueries({
        queryKey: ["eva-franchise-lsx-references", input.empresaId],
      });
    },
  });
}

export type FranchiseTaxReference = {
  id: string;
  version: string;
  taxRegime: "SIMPLES_NACIONAL" | "LUCRO_PRESUMIDO" | "LUCRO_REAL";
  regimeDetail: string | null;
  rateBps: number;
  effectiveFrom: string;
};

export function useFranchiseTaxReferences(empresaId?: string | null) {
  return useQuery({
    queryKey: ["eva-franchise-tax-references", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<{ references: FranchiseTaxReference[] }>(
        "eva_franchise_tax_references",
        { p_empresa_id: empresaId },
      );
      if (!result || !Array.isArray(result.references)) {
        throw new Error("Resposta inválida ao consultar o imposto de referência.");
      }
      return result.references;
    },
  });
}

export type RegisterTaxReferenceInput = {
  empresaId: string;
  version: string;
  taxRegime: FranchiseTaxReference["taxRegime"];
  regimeDetail: string | null;
  rateBps: number;
  effectiveFrom: string;
  reason: string;
  idempotencyKey: string;
};

export function useRegisterFranchiseTaxReference() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: RegisterTaxReferenceInput) => {
      const result = await rpc<{ referenceId: string }>("eva_franchise_tax_reference_register", {
        p_empresa_id: input.empresaId,
        p_version: input.version,
        p_tax_regime: input.taxRegime,
        p_regime_detail: input.regimeDetail,
        p_rate_bps: input.rateBps,
        p_effective_from: input.effectiveFrom,
        p_reason: input.reason,
        p_idempotency_key: input.idempotencyKey,
      });
      if (!result?.referenceId) {
        throw new Error("A confirmação do imposto de referência não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await queryClient.invalidateQueries({
        queryKey: ["eva-franchise-tax-references", input.empresaId],
      });
    },
  });
}

export type RevendaTeamPerformance = {
  businessUnitId: string;
  periodMonth: string;
  unassignedOpenLeads: number;
  sellers: Array<{
    userId: string;
    name: string;
    active: boolean;
    openLeads: number;
    newLeadsInMonth: number;
    convertedLeads: number;
    contractsInMonth: number;
    paidContractsInMonth: number;
    receivedInMonthCents: number;
    contractType: RevendaSellerContractType | null;
    goalCents: number | null;
  }>;
};

export function useRevendaTeamPerformance(
  empresaId?: string | null,
  businessUnitId?: string | null,
  periodMonth?: string | null,
) {
  return useQuery({
    queryKey: [
      "eva-revenda-team-performance",
      empresaId,
      businessUnitId ?? null,
      periodMonth ?? null,
    ],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<RevendaTeamPerformance>("eva_revenda_team_performance", {
        p_empresa_id: empresaId,
        p_business_unit_id: businessUnitId ?? null,
        p_period_month: periodMonth ?? null,
      });
      if (
        !result ||
        !Array.isArray(result.sellers) ||
        typeof result.unassignedOpenLeads !== "number"
      ) {
        throw new Error("Resposta inválida ao consultar os números da equipe.");
      }
      return result;
    },
  });
}

export type RevendaShareLineStatus = "frozen" | "preview" | "missing_lives" | "missing_reference";

export type RevendaShareStatement = {
  businessUnitId: string;
  periodMonth: string;
  shareBps: number;
  references: {
    taxRateBps: number | null;
    taxVersion: string | null;
    taxRegimeDetail: string | null;
    lsxCostPerLifeCents: number | null;
    lsxVersion: string | null;
    lsxTierCode: string | null;
  };
  lines: Array<{
    paymentId: string;
    contractId: string;
    contractNumber: string | null;
    sellerUserId: string | null;
    paidAt: string;
    receivedCents: number;
    coveredLives: number | null;
    coveredLivesSource: "contract" | "offer" | "missing";
    taxCents: number | null;
    lsxCents: number | null;
    baseCents: number | null;
    shareCents: number | null;
    status: RevendaShareLineStatus;
  }>;
  totals: {
    receivedCents: number;
    taxCents: number;
    lsxCents: number;
    baseCents: number;
    shareCents: number;
    frozenShareCents: number;
    previewShareCents: number;
    linesWithoutShare: number;
    payments: number;
  };
  /** Credit, month close and payout stay paused until the NF/LSX reconciliation. */
  payout: { status: "paused"; reason: string };
  mode: "statement";
  externalEffects: false;
};

export function useRevendaShareStatement(
  empresaId?: string | null,
  businessUnitId?: string | null,
  periodMonth?: string | null,
) {
  return useQuery({
    queryKey: [
      "eva-revenda-share-statement",
      empresaId,
      businessUnitId ?? null,
      periodMonth ?? null,
    ],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<RevendaShareStatement>("eva_revenda_share_statement", {
        p_empresa_id: empresaId,
        p_business_unit_id: businessUnitId ?? null,
        p_period_month: periodMonth ?? null,
      });
      if (
        !result ||
        result.mode !== "statement" ||
        result.externalEffects !== false ||
        !Array.isArray(result.lines) ||
        !result.totals ||
        result.payout?.status !== "paused"
      ) {
        throw new Error("Resposta inválida ao consultar o extrato da participação.");
      }
      return result;
    },
  });
}

export type RevendaTeamCandidate = { userId: string; name: string; email: string | null };

export function useRevendaTeamCandidates(
  empresaId?: string | null,
  businessUnitId?: string | null,
  enabled = true,
) {
  return useQuery({
    queryKey: ["eva-revenda-team-candidates", empresaId, businessUnitId],
    enabled: Boolean(enabled && empresaId && businessUnitId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId || !businessUnitId) throw new Error("escopo_da_revenda_obrigatorio");
      const result = await rpc<{ candidates: RevendaTeamCandidate[] }>(
        "eva_revenda_team_candidates",
        { p_empresa_id: empresaId, p_business_unit_id: businessUnitId },
      );
      if (!result || !Array.isArray(result.candidates)) {
        throw new Error("Resposta inválida ao consultar os vendedores disponíveis.");
      }
      return result.candidates;
    },
  });
}

const REVENDA_TEAM_QUERY_KEYS = [
  "eva-revenda-management",
  "eva-revenda-workspace",
  "eva-revenda-team-performance",
  "eva-revenda-team-candidates",
  "eva-revenda-seller-commission",
] as const;

export type RevendaSellerContractType = "CLT" | "MEI";

export type SetRevendaTeamMemberInput = {
  empresaId: string;
  businessUnitId: string;
  sellerUserId: string;
  active: boolean;
  /** Required when adding a seller; null keeps the current type. */
  contractType: RevendaSellerContractType | null;
  reason: string;
  idempotencyKey: string;
};

export function useSetRevendaTeamMember() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: SetRevendaTeamMemberInput) => {
      const result = await rpc<{ sellerUserId: string; active: boolean }>(
        "eva_revenda_team_member_set",
        {
          p_empresa_id: input.empresaId,
          p_business_unit_id: input.businessUnitId,
          p_seller_user_id: input.sellerUserId,
          p_active: input.active,
          p_contract_type: input.contractType,
          p_reason: input.reason,
          p_idempotency_key: input.idempotencyKey,
        },
      );
      if (result?.sellerUserId !== input.sellerUserId || result.active !== input.active) {
        throw new Error("A confirmação da alteração da equipe não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await Promise.all(
        REVENDA_TEAM_QUERY_KEYS.map((key) =>
          queryClient.invalidateQueries({ queryKey: [key, input.empresaId] }),
        ),
      );
    },
  });
}

export type ReassignRevendaLeadInput = {
  empresaId: string;
  businessUnitId: string;
  leadId: string;
  sellerUserId: string;
  reason: string;
  idempotencyKey: string;
};

export function useReassignRevendaLead() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: ReassignRevendaLeadInput) => {
      const result = await rpc<{ leadId: string; sellerUserId: string }>(
        "eva_revenda_reassign_lead",
        {
          p_empresa_id: input.empresaId,
          p_business_unit_id: input.businessUnitId,
          p_lead_id: input.leadId,
          p_seller_user_id: input.sellerUserId,
          p_reason: input.reason,
          p_idempotency_key: input.idempotencyKey,
        },
      );
      if (result?.leadId !== input.leadId || result.sellerUserId !== input.sellerUserId) {
        throw new Error("A confirmação da redistribuição do lead não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await Promise.all(
        REVENDA_TEAM_QUERY_KEYS.map((key) =>
          queryClient.invalidateQueries({ queryKey: [key, input.empresaId] }),
        ),
      );
    },
  });
}

export type SetRevendaSellerGoalInput = {
  empresaId: string;
  businessUnitId: string;
  sellerUserId: string;
  periodMonth: string;
  targetCents: number;
  reason: string;
  idempotencyKey: string;
};

export function useSetRevendaSellerGoal() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async (input: SetRevendaSellerGoalInput) => {
      const result = await rpc<{ sellerUserId: string; targetCents: number }>(
        "eva_revenda_seller_goal_set",
        {
          p_empresa_id: input.empresaId,
          p_business_unit_id: input.businessUnitId,
          p_seller_user_id: input.sellerUserId,
          p_period_month: input.periodMonth,
          p_target_cents: input.targetCents,
          p_reason: input.reason,
          p_idempotency_key: input.idempotencyKey,
        },
      );
      if (result?.sellerUserId !== input.sellerUserId) {
        throw new Error("A confirmação da meta não foi recebida.");
      }
      return result;
    },
    onSuccess: async (_result, input) => {
      await Promise.all(
        REVENDA_TEAM_QUERY_KEYS.map((key) =>
          queryClient.invalidateQueries({ queryKey: [key, input.empresaId] }),
        ),
      );
    },
  });
}

export type RevendaCommissionInstallmentStatus = "due" | "scheduled" | "cancelled" | "past";

export type RevendaSellerCommission = {
  userId: string;
  name: string;
  active: boolean;
  contractType: RevendaSellerContractType | null;
  goalCents: number | null;
  productionCents: number;
  goalProgressPercent: number | null;
  paidSalesInMonth: number;
  commissionDueCents: number;
  cancelledCents: number;
  upcomingCents: number;
  status: "ok" | "contract_type_missing" | "goal_missing";
  installments: Array<{
    contractId: string;
    contractNumber: string | null;
    saleMonth: string;
    installmentNumber: number;
    installmentCount: number;
    amountCents: number;
    dueMonth: string;
    status: RevendaCommissionInstallmentStatus;
  }>;
};

export type RevendaSellerCommissionStatement = {
  businessUnitId: string;
  periodMonth: string;
  payer: "franchise";
  sellers: RevendaSellerCommission[];
  totals: { commissionDueCents: number; cancelledCents: number; upcomingCents: number };
  mode: "preview";
  externalEffects: false;
};

/** What the franchise owes each of its sellers in the month (paid outside Eva). */
export function useRevendaSellerCommissionStatement(
  empresaId?: string | null,
  businessUnitId?: string | null,
  periodMonth?: string | null,
) {
  return useQuery({
    queryKey: [
      "eva-revenda-seller-commission",
      empresaId,
      businessUnitId ?? null,
      periodMonth ?? null,
    ],
    enabled: Boolean(empresaId),
    staleTime: 20_000,
    retry: false,
    queryFn: async () => {
      if (!empresaId) throw new Error("empresa_id_required");
      const result = await rpc<RevendaSellerCommissionStatement>(
        "eva_revenda_seller_commission_statement",
        {
          p_empresa_id: empresaId,
          p_business_unit_id: businessUnitId ?? null,
          p_period_month: periodMonth ?? null,
        },
      );
      if (
        !result ||
        result.mode !== "preview" ||
        result.externalEffects !== false ||
        !Array.isArray(result.sellers) ||
        !result.totals
      ) {
        throw new Error("Resposta inválida ao consultar a comissão dos vendedores.");
      }
      return result;
    },
  });
}

const REVENDA_ERROR_MESSAGES: Record<string, string> = {
  revenda_owner_required: "Só o dono ativo da Eva, com permissão de gestão, pode fazer isto.",
  tax_reference_invalid_input:
    "Confira a alíquota: use entre 0,01% e 100%, uma data de início e um motivo com pelo menos 5 letras.",
  tax_reference_already_exists:
    "Já existe uma alíquota aprovada com essa data de início ou com esse nome. Escolha outra data de início.",
  tax_reference_idempotency_conflict:
    "Este pedido já foi enviado com valores diferentes. Atualize a página e tente de novo.",
  lsx_reference_invalid_input:
    "Confira a referência da LSX: faixa de vidas, custo por vida, data de início e motivo.",
  lsx_reference_tier_overlap:
    "Já existe uma referência da LSX para essa faixa de vidas. Escolha outra data de início.",
  lsx_reference_immutable:
    "Uma referência aprovada não pode ser alterada. Registre uma nova com data de início posterior.",
  lsx_reference_idempotency_conflict:
    "Este pedido já foi enviado com valores diferentes. Atualize a página e tente de novo.",
  "Sem acesso referencia": "Você não tem permissão para ver ou registrar esta referência.",
  revenda_contract_type_required: "Escolha se o vendedor é CLT ou MEI.",
  revenda_manager_required: "Só a gestão da franquia ou o dono podem fazer isso.",
  revenda_seller_not_eligible:
    "Este usuário não está ativo como vendedor da empresa. Peça ao dono para revisar o cadastro.",
  revenda_seller_in_other_revenda: "Este vendedor já está ativo em outra revenda.",
  revenda_seller_not_in_team: "Escolha um vendedor ativo da própria equipe.",
  revenda_lead_not_found: "Este lead não pertence à fila desta franquia.",
  revenda_lead_closed: "Lead convertido, perdido ou arquivado não pode ser redistribuído.",
  revenda_idempotency_conflict: "Esta ação já foi enviada com outros dados. Atualize a tela.",
  revenda_invalid_input: "Dados incompletos. Escreva um motivo com pelo menos 5 letras.",
  revenda_not_found: "Revenda não encontrada ou ainda não configurada para vender.",
  revenda_not_ready_for_sales:
    "Esta franquia ainda não foi liberada para vender. Peça ao dono para concluir o cadastro.",
  revenda_period_invalid: "Mês inválido. Atualize a tela e tente de novo.",
  revenda_explicit_assignment_required:
    "Escolha a franquia na lista antes de continuar. Atualize a tela se ela não aparecer.",
  // Older read models still raise these plain texts without accents.
  "Sem acesso a unidade": "Seu usuário não tem acesso a esta franquia.",
  "Unidade inexistente": "Franquia não encontrada. Atualize a tela.",
  "Sessao obrigatoria": "Sua sessão expirou. Entre de novo.",
};

/** Como describeRevendaError, mas um erro sem código conhecido usa o texto padrão da tela. */
export function describeRevendaReferenceError(error: unknown, fallback: string): string {
  const message = error instanceof Error ? error.message : "";
  const code = Object.keys(REVENDA_ERROR_MESSAGES).find((key) => message.includes(key));
  return code ? REVENDA_ERROR_MESSAGES[code] : describeError(error, fallback);
}

/** Maps the server's stable error codes to plain Portuguese for the screens. */
export function describeRevendaError(error: unknown): string {
  const message = error instanceof Error ? error.message : "";
  const code = Object.keys(REVENDA_ERROR_MESSAGES).find((key) => message.includes(key));
  if (code) return REVENDA_ERROR_MESSAGES[code];
  // An unmapped server code (snake_case) is never shown as is.
  if (!message || /^[a-z0-9_:.-]+$/.test(message.trim())) {
    return "Não foi possível concluir a ação.";
  }
  return message;
}
