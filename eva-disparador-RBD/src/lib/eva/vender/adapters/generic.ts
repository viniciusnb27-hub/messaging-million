import { z } from "zod";
import { rawRpc } from "@/integrations/supabase/rpc";
import {
  RPC,
  VENDER_PRODUCT_LABEL,
  productPlanRowSchema,
  type ProductAvailability,
  type ProductPlan,
  type ProposalView,
  type QuoteInput,
  type SaleProductAdapter,
  type VenderProductCode,
} from "../contract";
import {
  customerNotice,
  nextStepText,
  paymentOfProposal,
  type SaveProposalInputExt,
} from "./shared";

/**
 * MobiPedidos e FreeMobi: venda genérica por `eva_product_sale_check`, `eva_product_proposal_*`
 * e `eva_product_plans_list` (RPC nova da frente E1). Se a RPC ainda não existir no banco, ou o
 * produto estiver desligado, o produto aparece como indisponível com motivo em português; a tela
 * nunca quebra. O preço é sempre o do plano aprovado no servidor.
 */
type RpcResult = { data: unknown; error: { message?: string } | null };
export type GenericRpc = (name: string, args?: Record<string, unknown>) => PromiseLike<RpcResult>;

const planRowSchema = productPlanRowSchema.extend({ planId: z.string().optional() });
const plansSchema = z.object({ enabled: z.boolean(), items: z.array(planRowSchema) });

const proposalRowSchema = z.object({
  id: z.string(),
  leadId: z.string().nullish(),
  productCode: z.string().nullish(),
  planCode: z.string().nullish(),
  plan: z.object({ code: z.string().nullish(), name: z.string().nullish() }).nullish(),
  quantity: z.number().nullish(),
  monthlyAmountCents: z.number(),
  status: z.enum(["DRAFT", "SENT", "EXPIRED", "ACCEPTED", "CONFIRMED", "CANCELLED"]),
  validUntil: z.string().nullish(),
});
type ProposalRow = z.infer<typeof proposalRowSchema>;

const BLOCKER_TEXT: Record<string, string> = {
  product_not_active: "O produto não está ativo.",
  sales_disabled: "A venda deste produto está desligada.",
  billing_disabled: "A cobrança deste produto está desligada.",
  catalog_unavailable: "O catálogo de planos ainda não está disponível.",
  plan_not_found: "Plano não encontrado.",
  plan_product_mismatch: "O plano escolhido não é deste produto.",
  plan_not_approved: "O plano ainda não foi aprovado.",
};

function blockersMessage(label: string, blockers: unknown): string | null {
  const list = Array.isArray(blockers)
    ? blockers.filter((item): item is string => typeof item === "string")
    : [];
  if (list.length === 0) return null;
  const reasons = list.map((code) => BLOCKER_TEXT[code] ?? "Falta configurar a venda.").join(" ");
  return `Não dá para vender o ${label} agora. ${reasons} Avise o financeiro.`;
}

function errorText(error: { message?: string } | null, fallback: string): string {
  const message = error?.message ?? "";
  if (message.includes("eva_product_sale_access_denied"))
    return "Sua conta não pode vender este produto nesta empresa.";
  if (message.includes("eva_product_proposal_closed"))
    return "A proposta já foi aceita ou cancelada e não pode mais ser alterada.";
  if (message.includes("eva_product_proposal_not_found"))
    return "Proposta não encontrada. Atualize a tela.";
  return fallback;
}

export function genericProductAdapter(
  code: VenderProductCode,
  rpc: GenericRpc = rawRpc,
): SaleProductAdapter {
  const label = VENDER_PRODUCT_LABEL[code];

  async function readPlans(empresaId: string) {
    const { data, error } = await rpc(RPC.productPlansList, {
      p_empresa_id: empresaId,
      p_product_code: code,
    });
    if (error) return null;
    const parsed = plansSchema.safeParse(data);
    return parsed.success ? parsed.data : null;
  }

  const approved = (items: z.infer<typeof plansSchema>["items"]) =>
    items.filter((item) => item.status.toLowerCase() === "approved");

  function toView(row: ProposalRow, leadId: string, plans: ProductPlan[]): ProposalView {
    const planCode = row.planCode ?? row.plan?.code ?? "";
    const planLabel =
      row.plan?.name ?? plans.find((plan) => plan.planCode === planCode)?.label ?? planCode;
    return {
      proposalId: row.id,
      leadId,
      productCode: code,
      planCode,
      planLabel,
      lives: row.quantity ?? 1,
      monthlyCents: row.monthlyAmountCents,
      billing: "PIX",
      status: row.status,
      validUntil: row.validUntil ?? null,
      nextStepText: nextStepText(row.status, "PIX"),
    };
  }

  async function plansFor(empresaId: string): Promise<ProductPlan[]> {
    const result = await readPlans(empresaId);
    if (!result?.enabled) return [];
    return approved(result.items).map((item) => ({
      productCode: code,
      planCode: item.planCode,
      label: item.label,
      detail: "cobrança mensal",
      referenceMonthlyCents: item.monthlyCents,
      customerKinds: ["PERSON", "COMPANY"],
      needsLives: false,
    }));
  }

  return {
    code,
    label,

    async availability(empresaId): Promise<ProductAvailability> {
      const result = await readPlans(empresaId);
      if (!result || !result.enabled) {
        return {
          available: false,
          reason: "sales_disabled",
          message: `Venda do ${label} desligada por enquanto.`,
        };
      }
      if (approved(result.items).length === 0) {
        return {
          available: false,
          reason: "no_plan",
          message: `Sem plano cadastrado para o ${label}.`,
        };
      }
      return { available: true };
    },

    listPlans: plansFor,

    async quote(input: QuoteInput) {
      const plan = (await plansFor(input.empresaId)).find((p) => p.planCode === input.planCode);
      if (!plan || plan.referenceMonthlyCents === null) {
        throw new Error(`Não foi possível obter o valor do plano do ${label} agora.`);
      }
      return { monthlyCents: plan.referenceMonthlyCents, note: null };
    },

    async saveProposal(input: SaveProposalInputExt) {
      const result = await readPlans(input.empresaId);
      const row = result?.enabled
        ? approved(result.items).find((item) => item.planCode === input.quote.planCode)
        : undefined;
      if (!row) throw new Error(`Sem plano disponível para vender o ${label}.`);

      if (row.planId) {
        const check = await rpc("eva_product_sale_check", {
          p_empresa_id: input.empresaId,
          p_product_code: code,
          p_plan_id: row.planId,
        });
        if (check.error) {
          throw new Error(errorText(check.error, "Não foi possível conferir a venda."));
        }
        const blocked = blockersMessage(
          label,
          (check.data as { saleBlockers?: unknown } | null)?.saleBlockers,
        );
        if (blocked) throw new Error(blocked);
      }

      const saved = await rpc("eva_product_proposal_save", {
        p_empresa_id: input.empresaId,
        p_proposal_id: null,
        p_payload: {
          productCode: code,
          planId: row.planId ?? null,
          planCode: row.planCode,
          leadId: input.leadId,
          quantity: 1,
          customer: { ...input.customer, kind: input.quote.customerKind },
        },
      });
      if (saved.error) {
        throw new Error(
          errorText(saved.error, "Não foi possível salvar a proposta. Tente de novo."),
        );
      }
      let parsed = proposalRowSchema.safeParse(saved.data);
      if (!parsed.success) {
        throw new Error("Resposta inesperada ao salvar a proposta. Atualize a tela.");
      }

      if (input.send) {
        const sent = await rpc("eva_product_proposal_send", { p_proposal_id: parsed.data.id });
        if (sent.error) {
          throw new Error(
            errorText(sent.error, "A proposta foi salva como rascunho, mas não foi enviada."),
          );
        }
        const again = proposalRowSchema.safeParse(sent.data);
        if (again.success) parsed = again;
      }
      return toView(parsed.data, input.leadId, await plansFor(input.empresaId));
    },

    async cancelProposal(_empresaId, proposalId) {
      const { error } = await rpc("eva_product_proposal_cancel", {
        p_proposal_id: proposalId,
        p_reason: "Cancelada pelo vendedor",
      });
      if (error) throw new Error(errorText(error, "Não foi possível cancelar a proposta."));
    },

    async listProposals(empresaId, leadId) {
      const { data, error } = await rpc("eva_product_proposals_list", {
        p_empresa_id: empresaId,
        p_product_code: code,
      });
      if (error) throw new Error(errorText(error, "Não foi possível carregar a proposta."));
      const rows = z.array(z.unknown()).safeParse(data);
      if (!rows.success) return [];
      const plans = await plansFor(empresaId);
      // Sem leadId na linha não dá para saber de qual lead é: não mostra proposta de outro cliente.
      return rows.data.flatMap((row) => {
        const parsed = proposalRowSchema.safeParse(row);
        return parsed.success && parsed.data.leadId === leadId
          ? [toView(parsed.data, leadId, plans)]
          : [];
      });
    },

    paymentOf: paymentOfProposal,

    customerMessage: ({ contactName, validUntil }) =>
      customerNotice({ productLabel: label, contactName, validUntil }),
  };
}
