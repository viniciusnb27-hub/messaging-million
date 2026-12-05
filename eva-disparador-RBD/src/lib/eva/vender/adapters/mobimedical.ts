import { proposalSentMessage } from "@/lib/eva/seller-handoff-client";
import {
  cancelSellerProposal,
  fetchPersonPlanPrices,
  listLeadProposals,
  quoteSellerProposal,
  saveSellerProposal,
  type ProposalBillingMode,
  type ProposalPlanCode,
  type ProposalQuote,
  type SellerProposal,
} from "@/lib/eva/seller-proposal-client";
import { PERSON_PLAN_OPTIONS, formatCents } from "@/lib/eva/seller-sale";
import { FAMILY_MIN_LIVES } from "@/lib/eva/lives-counter";
import {
  VENDER_PRODUCT_LABEL,
  type ProductPlan,
  type ProposalView,
  type QuoteInput,
  type SaleProductAdapter,
} from "../contract";
import {
  nextStepText,
  paymentOfProposal,
  type QuoteInputWithBilling,
  type QuoteResultExt,
  type SaveProposalInputExt,
} from "./shared";

/**
 * MobiMedical: embrulha, sem alterar, o fluxo que o vendedor já usa hoje
 * (seller-proposal-client, seller-proposal-link, seller-handoff-client, seller-sale).
 * O preço vem sempre da cotação do servidor (eva_seller_proposal_quote).
 */
const CODE = "MOBIMEDICAL" as const;
const LABEL = VENDER_PRODUCT_LABEL[CODE];

export const MOBIMEDICAL_COMPANY_PLAN_CODE = "COMPANY_LIVES";

function planCodeOf(input: QuoteInput): ProposalPlanCode {
  return input.customerKind === "COMPANY"
    ? MOBIMEDICAL_COMPANY_PLAN_CODE
    : (input.planCode as ProposalPlanCode);
}

/** Familiar com 3 vidas ou menos usa o preço do plano; só acima disso as vidas seguem ao servidor. */
function livesForQuote(input: QuoteInput): number | null {
  if (input.customerKind === "COMPANY") return input.lives;
  if (input.planCode === "FAMILY" && (input.lives ?? 0) > FAMILY_MIN_LIVES) return input.lives;
  return null;
}

function companyNote(quote: ProposalQuote): string | null {
  const tier = quote.tier;
  const prepaid =
    quote.prepaidAvailable === false ? "Neste número de vidas fecha só por fatura mensal." : null;
  let base: string | null = null;
  if (tier?.extraLifeAmountCents && quote.lives > tier.minLives) {
    base = `Preço de ${tier.minLives} vidas + ${formatCents(tier.extraLifeAmountCents)} por vida acima de ${tier.minLives}.`;
  } else if (tier?.bandAmountCents) {
    base = "Preço da tabela da Empresa para este número de vidas.";
  }
  return [base, prepaid].filter(Boolean).join(" ") || null;
}

function toView(proposal: SellerProposal): ProposalView {
  const billing = proposal.billingMode === "POSTPAID" ? "INVOICE" : "PIX";
  const planLabel =
    proposal.customerKind === "COMPANY"
      ? "Empresa"
      : (PERSON_PLAN_OPTIONS.find((item) => item.code === proposal.planCode)?.label ??
        proposal.planCode);
  return {
    proposalId: proposal.proposalId,
    leadId: proposal.leadId,
    productCode: CODE,
    planCode: proposal.planCode,
    planLabel,
    lives: proposal.lives,
    monthlyCents: proposal.monthlyAmountCents,
    billing,
    status: proposal.status,
    validUntil: proposal.validUntil,
    nextStepText: nextStepText(proposal.status, billing),
  };
}

export const mobimedicalAdapter: SaleProductAdapter = {
  code: CODE,
  label: LABEL,

  async availability() {
    return { available: true };
  },

  async listPlans(empresaId) {
    const prices = await fetchPersonPlanPrices(empresaId);
    const person: ProductPlan[] = PERSON_PLAN_OPTIONS.map((option) => ({
      productCode: CODE,
      planCode: option.code,
      label: option.label,
      detail: option.detail,
      referenceMonthlyCents: prices[option.code] ?? null,
      customerKinds: ["PERSON"],
      needsLives: option.code === "FAMILY",
    }));
    return [
      ...person,
      {
        productCode: CODE,
        planCode: MOBIMEDICAL_COMPANY_PLAN_CODE,
        label: "Empresa",
        detail: "preço por faixa de vidas",
        referenceMonthlyCents: null,
        customerKinds: ["COMPANY"],
        needsLives: true,
      },
    ];
  },

  async quote(input: QuoteInputWithBilling): Promise<QuoteResultExt> {
    const quote = await quoteSellerProposal(
      input.empresaId,
      input.customerKind,
      planCodeOf(input),
      livesForQuote(input),
    );
    return {
      monthlyCents: quote.monthlyAmountCents,
      note: input.customerKind === "COMPANY" ? companyNote(quote) : null,
      prepaidAvailable: input.customerKind === "COMPANY" ? quote.prepaidAvailable === true : true,
    };
  },

  async saveProposal(input: SaveProposalInputExt) {
    const { quote, customer } = input;
    const company = quote.customerKind === "COMPANY";
    // Pessoa: o PIX é o único caminho. Empresa: PIX só se o servidor liberar; senão, fatura mensal.
    const billingMode: ProposalBillingMode =
      company && input.billing === "INVOICE" ? "POSTPAID" : "PREPAID";
    const saved = await saveSellerProposal(input.empresaId, {
      leadId: input.leadId,
      customerKind: quote.customerKind,
      planCode: planCodeOf(quote),
      lives: livesForQuote(quote) ?? undefined,
      billingMode,
      holderCpf: company ? (input.holderCpf ?? "") : customer.document,
      companyCnpj: company ? customer.document : undefined,
      companyLegalName: company ? customer.companyLegalName : undefined,
      send: input.send,
    });
    return toView(saved);
  },

  async cancelProposal(empresaId, proposalId) {
    await cancelSellerProposal(empresaId, proposalId);
  },

  async listProposals(empresaId, leadId) {
    return (await listLeadProposals(empresaId, leadId)).map(toView);
  },

  paymentOf: paymentOfProposal,

  customerMessage({ contactName, validUntil }) {
    return proposalSentMessage(contactName, validUntil, LABEL);
  },
};
