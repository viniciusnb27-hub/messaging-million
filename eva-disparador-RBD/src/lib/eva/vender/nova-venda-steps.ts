import { z } from "zod";
import { supabase } from "@/integrations/supabase/client";
import { PERSON_PLAN_OPTIONS } from "@/lib/eva/seller-sale";
import { quoteSellerProposal, type ProposalPlanCode } from "@/lib/eva/seller-proposal-client";
import {
  NOVA_VENDA_NAME_MAX,
  NOVA_VENDA_NAME_MIN,
  digitsOnly,
  documentLooksValid,
  novaVendaErrorMessage,
  parseNovaVendaResultado,
  phoneLooksValid,
  type NovaVendaPrefill,
  type NovaVendaResultado,
} from "@/lib/eva/vendedor-nova-venda";
import {
  RPC,
  productPlansListSchema,
  type CustomerDraft,
  type CustomerKind,
  type ProductPlan,
  type QuoteResult,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";

/**
 * Máquina de passos da Nova venda (Trem V1, frente G). Tudo aqui é puro ou é um wrapper fino de
 * RPC: a folha só desenha. Preço, duplicado e bloqueio são do servidor; a tela nunca calcula.
 */

/** Rascunho da folha só em memória (nada de CPF ou telefone em storage). Vale até recarregar. */
let draftMemo: { empresaId: string; draft: NovaVendaDraft; step: NovaVendaStep } | null = null;
export function saveDraftMemo(empresaId: string, draft: NovaVendaDraft, step: NovaVendaStep) {
  draftMemo = { empresaId, draft, step };
}
export function readDraftMemo(empresaId: string) {
  return draftMemo && draftMemo.empresaId === empresaId ? draftMemo : null;
}
export function clearDraftMemo() {
  draftMemo = null;
}

/** O WhatsApp do passo 1 já vale no passo 3: preenche o do cliente se ainda estiver vazio. */
export function withCustomerPhone(draft: NovaVendaDraft): NovaVendaDraft {
  if (draft.customer.phone.trim()) return draft;
  return { ...draft, customer: { ...draft.customer, phone: nationalDigits(draft.phone) } };
}

export const NOVA_VENDA_STEPS = ["whatsapp", "produto", "cliente"] as const;
export type NovaVendaStep = (typeof NOVA_VENDA_STEPS)[number];

export const NOVA_VENDA_STEP_TITLE: Record<NovaVendaStep, string> = {
  whatsapp: "WhatsApp do cliente",
  produto: "Produto e plano",
  cliente: "Dados do cliente",
};

export type NovaVendaDraft = {
  phone: string;
  productCode: VenderProductCode;
  planCode: string | null;
  lives: number;
  customer: CustomerDraft;
  note: string;
};

export const EMPTY_CUSTOMER_DRAFT: CustomerDraft = {
  name: "",
  phone: "",
  document: "",
  companyLegalName: "",
  email: "",
  postalCode: "",
  city: "",
  state: "",
};

export function emptyDraft(productCode: VenderProductCode = "MOBIMEDICAL"): NovaVendaDraft {
  return {
    phone: "",
    productCode,
    planCode: null,
    lives: 1,
    customer: { ...EMPTY_CUSTOMER_DRAFT },
    note: "",
  };
}

/** Rascunho com algo digitado: fechar a folha pede confirmação. */
export function isDraftDirty(draft: NovaVendaDraft, base: NovaVendaDraft = emptyDraft()): boolean {
  return (
    draft.phone.trim() !== "" ||
    draft.note.trim() !== "" ||
    draft.customer.name.trim() !== "" ||
    draft.customer.document.trim() !== "" ||
    draft.planCode !== base.planCode ||
    draft.productCode !== base.productCode
  );
}

// ── Máscara e validação ─────────────────────────────────────────────────────────────────────
/** Só dígitos nacionais (DDD + número), sem o 55, no máximo 11. */
export function nationalDigits(value: string): string {
  const digits = digitsOnly(value);
  const national = digits.length > 11 && digits.startsWith("55") ? digits.slice(2) : digits;
  return national.slice(0, 11);
}

/** (41) 99999-0000 ou (41) 3333-4444 enquanto digita. */
export function maskPhone(value: string): string {
  const d = nationalDigits(value);
  if (d.length === 0) return "";
  if (d.length <= 2) return `(${d}`;
  if (d.length <= 6) return `(${d.slice(0, 2)}) ${d.slice(2)}`;
  if (d.length <= 10) return `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`;
  return `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}`;
}

/** Número completo o bastante para perguntar ao servidor (10 ou 11 dígitos nacionais). */
export const phoneIsComplete = (value: string) => phoneLooksValid(nationalDigits(value));

export type StepErrors = Partial<Record<"phone" | "plan" | "lives" | "name" | "document", string>>;

export function stepErrors(step: NovaVendaStep, draft: NovaVendaDraft): StepErrors {
  const errors: StepErrors = {};
  if (step === "whatsapp") {
    if (!draft.phone.trim()) errors.phone = "Informe o WhatsApp do cliente.";
    else if (!phoneIsComplete(draft.phone)) errors.phone = "WhatsApp inválido. Use DDD e número.";
  }
  if (step === "produto") {
    if (!draft.planCode) errors.plan = "Escolha o plano.";
    if (draft.lives < 1) errors.lives = "Informe ao menos 1 vida.";
  }
  if (step === "cliente") {
    const name = draft.customer.name.trim();
    if (name.length < NOVA_VENDA_NAME_MIN) errors.name = "Informe o nome do cliente.";
    else if (name.length > NOVA_VENDA_NAME_MAX) errors.name = "O nome está longo demais.";
    if (!documentLooksValid(draft.customer.document)) errors.document = "CPF ou CNPJ inválido.";
  }
  return errors;
}

export const stepIsValid = (step: NovaVendaStep, draft: NovaVendaDraft) =>
  Object.keys(stepErrors(step, draft)).length === 0;

export function nextStep(step: NovaVendaStep): NovaVendaStep {
  const index = NOVA_VENDA_STEPS.indexOf(step);
  return NOVA_VENDA_STEPS[Math.min(index + 1, NOVA_VENDA_STEPS.length - 1)];
}

export function prevStep(step: NovaVendaStep): NovaVendaStep {
  const index = NOVA_VENDA_STEPS.indexOf(step);
  return NOVA_VENDA_STEPS[Math.max(index - 1, 0)];
}

export const isLastStep = (step: NovaVendaStep) => step === NOVA_VENDA_STEPS[2];

/** CNPJ (14) é empresa; o resto é pessoa. Plano só de empresa também força empresa. */
export function customerKindFor(draft: NovaVendaDraft, plan: ProductPlan | null): CustomerKind {
  if (plan && plan.customerKinds.length === 1) return plan.customerKinds[0];
  return draft.customer.document.replace(/[^0-9a-zA-Z]/g, "").length === 14 ? "COMPANY" : "PERSON";
}

/** Troca de produto zera plano e vidas (o plano antigo não existe no outro produto). */
export function withProduct(draft: NovaVendaDraft, productCode: VenderProductCode): NovaVendaDraft {
  if (draft.productCode === productCode) return draft;
  return { ...draft, productCode, planCode: null, lives: 1 };
}

/** Escolher plano acerta as vidas mínimas: Individual 1, Duplo 2, o resto o mínimo do plano. */
export function withPlan(draft: NovaVendaDraft, plan: ProductPlan): NovaVendaDraft {
  const lives =
    plan.planCode === "INDIVIDUAL"
      ? 1
      : plan.planCode === "DUAL"
        ? 2
        : plan.needsLives
          ? Math.max(draft.lives, plan.planCode === "FAMILY" ? 3 : 1)
          : 1;
  return { ...draft, planCode: plan.planCode, lives };
}

// ── Checagem do número (passo 1) ────────────────────────────────────────────────────────────
export type Checagem =
  | { status: "livre"; whatsappValidado: boolean }
  | { status: "meu"; leadId: string }
  | { status: "outro" }
  | { status: "bloqueado" }
  | { status: "telefone_invalido" }
  | { status: "sem_funil" };

const checagemSchema = z.discriminatedUnion("status", [
  z.object({ status: z.literal("livre"), whatsappValidado: z.boolean().optional() }),
  z.object({ status: z.literal("meu"), leadId: z.uuid() }),
  z.object({ status: z.literal("outro") }),
  z.object({ status: z.literal("bloqueado") }),
  z.object({ status: z.literal("telefone_invalido") }),
  z.object({ status: z.literal("sem_funil") }),
]);

export function parseChecagem(raw: unknown): Checagem | null {
  const parsed = checagemSchema.safeParse(raw);
  if (!parsed.success) return null;
  if (parsed.data.status === "livre") {
    return { status: "livre", whatsappValidado: parsed.data.whatsappValidado ?? false };
  }
  return parsed.data;
}

type Rpc = (
  name: string,
  args: Record<string, unknown>,
) => PromiseLike<{ data: unknown; error: { message?: string; code?: string } | null }>;

const rpc: Rpc = (name, args) => (supabase.rpc as unknown as Rpc)(name, args);

export const CHECAGEM_ERRO = "Não foi possível conferir o número agora. Tente de novo.";

/** `eva_vendedor_venda_checar`: o servidor diz se o número é livre, meu, de outro ou bloqueado. */
export async function checarNumero(empresaId: string, phone: string): Promise<Checagem> {
  const { data, error } = await rpc("eva_vendedor_venda_checar", {
    p_empresa_id: empresaId,
    p_telefone: phone,
    p_cpf: null,
    p_cnpj: null,
  });
  if (error) throw new Error(novaVendaErrorMessage(error) || CHECAGEM_ERRO);
  const result = parseChecagem(data);
  if (!result) throw new Error(CHECAGEM_ERRO);
  return result;
}

// ── Criação (passo 3) ───────────────────────────────────────────────────────────────────────
export type NovaVendaOrigin = "desk" | "field";
/** Origem gravada na venda: só a porta a porta grava; o balcão fica nulo (default do banco). */
export const origemParam = (origin: NovaVendaOrigin): "pap" | null =>
  origin === "field" ? "pap" : null;

/** A RPC ainda não conhece os parâmetros novos (banco da E1 não aplicado). */
export function isUnknownParamError(error: { message?: string; code?: string } | null): boolean {
  if (!error) return false;
  const message = error.message ?? "";
  return (
    error.code === "PGRST202" ||
    error.code === "42883" ||
    /could not find the function|function .* does not exist|p_product_code|p_origem/i.test(message)
  );
}

/**
 * Cria o lead por `eva_vendedor_venda_criar`. Manda `p_product_code` e `p_origem`; se o banco
 * ainda não os aceita, repete a chamada antiga sem eles.
 */
export async function criarVenda(
  empresaId: string,
  draft: NovaVendaDraft,
  origin: NovaVendaOrigin,
): Promise<NovaVendaResultado> {
  const base = {
    p_empresa_id: empresaId,
    p_nome: draft.customer.name.trim(),
    p_telefone: draft.phone.trim(),
    p_documento: draft.customer.document.trim() || null,
    p_observacao: draft.note.trim() || null,
  };
  let { data, error } = await rpc(RPC.vendedorVendaCriar, {
    ...base,
    p_product_code: draft.productCode,
    p_origem: origemParam(origin),
  });
  if (error && isUnknownParamError(error)) {
    ({ data, error } = await rpc(RPC.vendedorVendaCriar, base));
  }
  if (error) throw new Error(novaVendaErrorMessage(error));
  const result = parseNovaVendaResultado(data);
  if (!result) throw new Error(novaVendaErrorMessage(null));
  return result;
}

/** Dados para a aba Venda abrir já preenchida (o documento fica só na sessão da aba). */
export function prefillFor(
  draft: NovaVendaDraft,
  kind: CustomerKind,
  semConversa: boolean,
): NovaVendaPrefill {
  const plan = draft.planCode;
  return {
    kind,
    plan: plan === "DUAL" || plan === "FAMILY" ? plan : "INDIVIDUAL",
    lives: Math.max(1, Math.min(draft.lives, 100000)),
    document: draft.customer.document.replace(/[^0-9a-zA-Z]/g, ""),
    name: draft.customer.name.trim(),
    semConversa,
  };
}

// ── Planos e cotação (passo 2) ──────────────────────────────────────────────────────────────
const MOBIMEDICAL_COMPANY_PLAN: ProductPlan = {
  productCode: "MOBIMEDICAL",
  planCode: "COMPANY_LIVES",
  label: "Empresa",
  detail: "preço por vida",
  referenceMonthlyCents: null,
  customerKinds: ["COMPANY"],
  needsLives: true,
};

/** Planos do MobiMedical (fixos no servidor, preço vem da cotação). */
export function mobimedicalPlans(): ProductPlan[] {
  return [
    ...PERSON_PLAN_OPTIONS.map(
      (item): ProductPlan => ({
        productCode: "MOBIMEDICAL",
        planCode: item.code,
        label: item.label,
        detail: item.detail,
        referenceMonthlyCents: null,
        customerKinds: ["PERSON"],
        needsLives: item.code === "FAMILY",
      }),
    ),
    MOBIMEDICAL_COMPANY_PLAN,
  ];
}

export const PLANOS_ERRO = "Não foi possível carregar os planos agora.";

/** Planos do produto. Outros vêm de `eva_product_plans_list`; falha lança erro (não vira lista vazia). */
export async function loadPlans(
  empresaId: string,
  productCode: VenderProductCode,
): Promise<ProductPlan[]> {
  if (productCode === "MOBIMEDICAL") return mobimedicalPlans();
  const { data, error } = await rpc(RPC.productPlansList, {
    p_empresa_id: empresaId,
    p_product_code: productCode,
  });
  if (error) throw new Error(PLANOS_ERRO);
  const parsed = productPlansListSchema.safeParse(data);
  if (!parsed.success) throw new Error(PLANOS_ERRO);
  if (!parsed.data.enabled) return [];
  return parsed.data.items
    .filter((row) => row.productCode === productCode && row.status.toUpperCase() === "ACTIVE")
    .map(
      (row): ProductPlan => ({
        productCode,
        planCode: row.planCode,
        label: row.label,
        detail: row.billingInterval === "MONTHLY" ? "cobrança mensal" : row.billingInterval,
        referenceMonthlyCents: row.monthlyCents,
        customerKinds: ["PERSON", "COMPANY"],
        needsLives: false,
      }),
    );
}

/** Cotação ao vivo. MobiMedical: servidor (mesma conta da proposta). Outros: preço de referência. */
export async function quoteDraft(
  empresaId: string,
  draft: NovaVendaDraft,
  plan: ProductPlan,
): Promise<QuoteResult | null> {
  if (plan.productCode !== "MOBIMEDICAL") {
    return plan.referenceMonthlyCents == null
      ? null
      : { monthlyCents: plan.referenceMonthlyCents, note: "valor de referência" };
  }
  const code = plan.planCode as ProposalPlanCode;
  const company = code === "COMPANY_LIVES";
  const lives = company
    ? Math.max(1, draft.lives)
    : code === "FAMILY" && draft.lives > 3
      ? draft.lives
      : null;
  const quote = await quoteSellerProposal(empresaId, company ? "COMPANY" : "PERSON", code, lives);
  return { monthlyCents: quote.monthlyAmountCents, note: null };
}
