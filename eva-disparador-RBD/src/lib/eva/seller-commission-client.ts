import { evaRpc } from "@/integrations/supabase/rpc";

/**
 * Seller commission preview owned by the franchise release (PR #457, migration
 * 20261019130200): one plan monthly fee paid in 3 monthly installments, only for paid
 * sales; CLT earns above the goal, MEI on every paid sale. Scoped to auth.uid().
 */
export type SellerCommissionInstallment = {
  contractId: string;
  contractNumber: string | null;
  saleMonth: string;
  installmentNumber: number;
  installmentCount: number;
  amountCents: number;
  dueMonth: string;
  status: "due" | "scheduled" | "cancelled" | "not_eligible";
};

export type SellerCommissionPreview = {
  sellerUserId: string;
  periodMonth: string;
  businessUnitId: string | null;
  revendaName: string | null;
  contractType: "CLT" | "MEI" | null;
  goalCents: number | null;
  productionCents: number;
  goalProgressPercent: number | null;
  paidSalesInMonth: number;
  commissionDueCents: number;
  cancelledCents: number;
  upcomingCents: number;
  installments: SellerCommissionInstallment[];
  status: "ok" | "not_franchise_seller" | "contract_type_missing" | "goal_missing";
  mode: "preview";
  externalEffects: false;
};

/** The viewer is not a seller session of this company (C-Level, admin, another company). */
export const COMMISSION_NOT_A_SELLER = "not_a_seller" as const;

/**
 * Returns null while the preview RPC is not deployed yet ("em breve") and
 * COMMISSION_NOT_A_SELLER when the server refuses the session (42501
 * seller_session_required): that is not a failure, the viewer just has no commission.
 */
export async function fetchSellerCommissionPreview(
  empresaId: string,
): Promise<SellerCommissionPreview | typeof COMMISSION_NOT_A_SELLER | null> {
  const { data, error } = await evaRpc("eva_seller_commission_preview", {
    p_empresa_id: empresaId,
  });
  if (error) {
    if (isMissingFunction(error)) return null;
    if (error.code === "42501" || /seller_session_required/.test(error.message ?? "")) {
      return COMMISSION_NOT_A_SELLER;
    }
    throw new Error("commission_preview_unavailable");
  }
  const value = data as SellerCommissionPreview | null;
  if (!value || value.mode !== "preview" || value.externalEffects !== false) {
    throw new Error("commission_preview_invalid");
  }
  return value;
}

function isMissingFunction(error: { code?: string; message?: string }) {
  return (
    error.code === "PGRST202" ||
    error.code === "42883" ||
    /could not find the function|does not exist/i.test(error.message ?? "")
  );
}

export const COMMISSION_STATUS_MESSAGES: Record<
  Exclude<SellerCommissionPreview["status"], "ok">,
  string
> = {
  not_franchise_seller:
    "Você ainda não está ligado a uma franquia. Fale com o seu gestor para começar a receber comissão.",
  contract_type_missing:
    "O seu tipo de contrato (CLT ou MEI) ainda não foi cadastrado. Até lá a comissão fica em zero.",
  goal_missing:
    "A sua meta ainda não foi definida. Vendedor CLT recebe sobre o que passar da meta; até lá fica em zero.",
};

export const INSTALLMENT_STATUS_LABELS: Record<SellerCommissionInstallment["status"], string> = {
  due: "A receber neste mês",
  scheduled: "Próximos meses",
  cancelled: "Cancelada",
  not_eligible: "Não conta (abaixo da meta)",
};
