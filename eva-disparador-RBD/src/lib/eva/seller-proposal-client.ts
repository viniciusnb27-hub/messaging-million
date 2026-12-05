import type { Json } from "@/integrations/supabase/types";
import { evaRpc, type EvaRpcResult } from "@/integrations/supabase/rpc";

/**
 * Seller proposal pre-assembly (migration 20261019130000). The seller never sends a
 * payment link: the customer accepts and pays the proposal in the patient portal.
 * Prices are always computed by the database; the browser only sends the plan choice.
 */
export type ProposalCustomerKind = "PERSON" | "COMPANY";
export type ProposalPlanCode = "INDIVIDUAL" | "DUAL" | "FAMILY" | "COMPANY_LIVES";
export type ProposalBillingMode = "PREPAID" | "POSTPAID";
export type ProposalStatus = "DRAFT" | "SENT" | "EXPIRED" | "ACCEPTED" | "CONFIRMED" | "CANCELLED";

export type SellerProposal = {
  proposalId: string;
  leadId: string;
  customerKind: ProposalCustomerKind;
  planCode: ProposalPlanCode;
  lives: number;
  unitAmountCents: number;
  monthlyAmountCents: number;
  billingMode: ProposalBillingMode;
  nr1Interest: boolean;
  holderCpfMasked: string | null;
  companyCnpjMasked: string | null;
  companyLegalName: string | null;
  status: ProposalStatus;
  validUntil: string | null;
  sentAt: string | null;
  acceptedAt: string | null;
  confirmedAt: string | null;
  cancelledAt: string | null;
  revision: number;
  updatedAt: string;
  contactName?: string;
};

export type SellerProposalInput = {
  leadId: string;
  customerKind: ProposalCustomerKind;
  planCode: ProposalPlanCode;
  lives?: number;
  billingMode: ProposalBillingMode;
  holderCpf: string;
  companyCnpj?: string;
  companyLegalName?: string;
  send: boolean;
};

// Same rule as the portal checkout (private.eva_patient_plan_company_input_valid and
// src/lib/patient-plan-selection.ts), enforced again by eva_seller_proposal_save.
export const COMPANY_NAME_MIN = 3;
export const COMPANY_NAME_MAX = 180;

export function companyLegalNameValid(name: string): boolean {
  const trimmed = name.trim();
  return (
    trimmed.length >= COMPANY_NAME_MIN &&
    trimmed.length <= COMPANY_NAME_MAX &&
    ![...name].some((character) => character.charCodeAt(0) < 32 || character.charCodeAt(0) === 127)
  );
}

const ERROR_MESSAGES: Record<string, string> = {
  sales_proposal_holder_cpf_invalid: "CPF do titular inválido. Confira os 11 números.",
  sales_proposal_company_cnpj_invalid: "CNPJ inválido. Confira os 14 números.",
  sales_proposal_company_name_required:
    "Informe a razão social da empresa, de 3 a 180 caracteres (o mesmo limite do portal).",
  sales_proposal_billing_mode_invalid: "Fatura mensal (pós-pago) é só para empresas.",
  sales_proposal_prepaid_company_unavailable:
    "Neste número de vidas a Empresa, por enquanto, só fecha por fatura mensal.",
  sales_proposal_company_lives_exceeded:
    "Acima do máximo de vidas da tabela da Empresa. Reduza as vidas ou fale com a gestão.",
  sales_proposal_company_price_invalid: "Tabela de preços inválida. Confira os valores.",
  sales_proposal_plan_invalid: "Escolha o plano e o número de vidas.",
  sales_proposal_family_lives_disabled:
    "Familiar com mais de 3 vidas ainda não está liberado. Use 3 vidas ou fale com a gestão.",
  sales_proposal_price_unavailable: "Preço deste plano ainda não cadastrado. Avise o financeiro.",
  sales_proposal_already_accepted:
    "O cliente já aceitou a proposta. Ela não pode mais ser alterada.",
  sales_proposal_not_cancellable: "Esta proposta não pode mais ser cancelada.",
  sales_proposal_lead_not_found: "Este lead não está na sua carteira.",
  sales_proposal_not_allowed: "Sua conta não pode montar propostas nesta empresa.",
  sales_proposal_not_found: "Proposta não encontrada. Atualize a tela.",
  sales_proposal_session_required: "Sua sessão expirou. Entre de novo na Eva.",
  sales_proposal_unknown_fields: "A tela está desatualizada. Recarregue a página e tente de novo.",
  postpaid_authorization_required:
    "Fatura mensal (pós-pago) precisa da autorização da Diretoria para este CNPJ. Salve como rascunho e peça a autorização.",
  postpaid_authorization_lives_exceeded:
    "Mais vidas do que a Diretoria autorizou para este CNPJ. Reduza as vidas ou peça um novo limite.",
};

/** Mensagens em português já mapeadas: só estas podem ser mostradas ao vendedor. */
export const isKnownProposalMessage = (message: string) =>
  Object.values(ERROR_MESSAGES).includes(message);

const SAVE_FALLBACK = "Não foi possível salvar a proposta. Tente de novo.";

export function proposalErrorMessage(
  error: { message?: string } | null | undefined,
  fallback = SAVE_FALLBACK,
) {
  const code = error?.message?.match(/(?:sales_proposal|postpaid_authorization)_[a-z_]+/)?.[0];
  return (code && ERROR_MESSAGES[code]) || fallback;
}

function unwrap<T>({ data, error }: EvaRpcResult<unknown>, fallback = SAVE_FALLBACK): T {
  if (error) throw new Error(proposalErrorMessage(error, fallback));
  return data as T;
}

export async function saveSellerProposal(empresaId: string, input: SellerProposalInput) {
  const payload: Record<string, Json | undefined> = {
    leadId: input.leadId,
    customerKind: input.customerKind,
    planCode: input.planCode,
    billingMode: input.billingMode,
    holderCpf: input.holderCpf.replace(/\D/g, ""),
    send: input.send,
  };
  // Familiar com pessoas a mais: só as vidas seguem; o valor é sempre calculado no servidor.
  if (input.customerKind === "PERSON" && input.planCode === "FAMILY" && (input.lives ?? 3) > 3) {
    payload.lives = input.lives;
  }
  if (input.customerKind === "COMPANY") {
    payload.lives = input.lives;
    payload.companyCnpj = (input.companyCnpj ?? "").replace(/\D/g, "");
    payload.companyLegalName = (input.companyLegalName ?? "").trim();
  }
  return unwrap<SellerProposal>(
    await evaRpc("eva_seller_proposal_save", { p_empresa_id: empresaId, p_input: payload }),
  );
}

export type ProposalQuote = {
  lives: number;
  monthlyAmountCents: number;
  unitAmountCents: number;
  extraPersonAmountCents: number | null;
  extraPersonMaxLives: number | null;
  /** Empresa: máximo de vidas da tabela vigente (nulo = sem máximo informado). */
  maxLives?: number | null;
  /** Empresa: o PIX pré-pago do portal aceita este preço (catálogo COMPANY_1..4). */
  prepaidAvailable?: boolean;
  /** Empresa: true = regra nova por faixa (flag ligada); false = preço por vida de hoje. */
  priceBands?: boolean;
  tier?: {
    minLives: number;
    maxLives: number | null;
    unitAmountCents: number;
    bandAmountCents?: number | null;
    extraLifeAmountCents?: number | null;
  };
};

export type CompanyPriceBand = {
  minLives: number;
  maxLives: number | null;
  amountCents: number;
  unitAmountCents: number | null;
  extraLifeAmountCents: number | null;
};

export type CompanyPriceTable = {
  /** false = flag eva.proposta_empresa_preco_faixa desligada: a tela segue o catálogo de hoje. */
  enabled?: boolean;
  effectiveFrom: string | null;
  maxLives: number | null;
  bands: CompanyPriceBand[];
};

/** Tabela vigente da Empresa (o C-level edita no banco); a tela só mostra. */
export async function fetchCompanyPriceTable(empresaId: string) {
  return unwrap<CompanyPriceTable>(
    await evaRpc("eva_sales_proposal_company_price_table", { p_empresa_id: empresaId }),
    "Não foi possível carregar a tabela de preços da Empresa.",
  );
}

/** Prévia do preço: sempre a cotação do servidor (nenhum valor fixo na tela). */
export async function quoteSellerProposal(
  empresaId: string,
  customerKind: ProposalCustomerKind,
  planCode: ProposalPlanCode,
  lives: number | null,
) {
  return unwrap<ProposalQuote>(
    await evaRpc("eva_seller_proposal_quote", {
      p_empresa_id: empresaId,
      p_customer_kind: customerKind,
      p_plan_code: planCode,
      p_lives: lives,
    }),
    "Não foi possível calcular o valor agora.",
  );
}

/**
 * Preço mensal de cada plano de pessoa, direto da cotação do servidor (a mesma da proposta).
 * Plano cuja cotação falha fica nulo: a tela mostra "preço indisponível", nunca um valor antigo.
 */
export async function fetchPersonPlanPrices(
  empresaId: string,
  codes: readonly ProposalPlanCode[] = ["INDIVIDUAL", "DUAL", "FAMILY"],
): Promise<Partial<Record<ProposalPlanCode, number | null>>> {
  const entries = await Promise.all(
    codes.map(async (code) => {
      try {
        const quote = await quoteSellerProposal(empresaId, "PERSON", code, null);
        return [code, quote.monthlyAmountCents] as const;
      } catch {
        return [code, null] as const;
      }
    }),
  );
  return Object.fromEntries(entries);
}

export async function cancelSellerProposal(empresaId: string, proposalId: string) {
  return unwrap<SellerProposal>(
    await evaRpc("eva_seller_proposal_cancel", {
      p_empresa_id: empresaId,
      p_proposal_id: proposalId,
    }),
    "Não foi possível cancelar a proposta. Tente de novo.",
  );
}

export async function listLeadProposals(empresaId: string, leadId: string) {
  return unwrap<SellerProposal[]>(
    await evaRpc("eva_seller_proposals_for_lead", { p_empresa_id: empresaId, p_lead_id: leadId }),
    "Não foi possível carregar a proposta. Atualize a tela.",
  );
}

export async function listMyProposals(empresaId: string) {
  return unwrap<SellerProposal[]>(
    await evaRpc("eva_seller_my_proposals", { p_empresa_id: empresaId }),
    "Não foi possível carregar suas propostas.",
  );
}

export function proposalStatusLabel(proposal: Pick<SellerProposal, "status" | "billingMode">) {
  switch (proposal.status) {
    case "DRAFT":
      return "Rascunho (o cliente ainda não vê)";
    case "SENT":
      return "Enviada — aguardando o cliente no portal";
    case "EXPIRED":
      return "Vencida — envie de novo";
    case "ACCEPTED":
      return proposal.billingMode === "POSTPAID"
        ? "Aceita — aguardando o aceite da fatura mensal"
        : "Aceita — aguardando o pagamento PIX";
    case "CONFIRMED":
      return proposal.billingMode === "POSTPAID" ? "Ativa (fatura aceita)" : "Paga / ativa";
    case "CANCELLED":
      return "Cancelada";
  }
}

/** The three customer-facing steps the seller follows: enviada → aceita → paga/ativa. */
export function proposalStep(status: ProposalStatus): 0 | 1 | 2 | 3 {
  if (status === "CONFIRMED") return 3;
  if (status === "ACCEPTED") return 2;
  if (status === "SENT") return 1;
  return 0;
}

export function proposalOpen(status: ProposalStatus) {
  return status === "DRAFT" || status === "SENT" || status === "ACCEPTED";
}
