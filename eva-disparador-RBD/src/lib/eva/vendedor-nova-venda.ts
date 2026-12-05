import { z } from "zod";
import { evaRpc } from "@/integrations/supabase/rpc";
import { configuredPatientHost } from "@/lib/patient-host";
import type { ProposalCustomerKind, ProposalPlanCode } from "@/lib/eva/seller-proposal-client";

/**
 * Nova venda do vendedor (Trem 50, F50-N): flag `eva.vendedor_nova_venda`, desligada.
 * O vendedor cria o próprio lead no funil Comercial MobiMedical (etapa Em contato, pela chave) e cai
 * na aba Venda. O preço nunca é calculado aqui: a prévia vem de `eva_seller_proposal_quote`.
 */
export const FLAG_VENDEDOR_NOVA_VENDA = "eva.vendedor_nova_venda";

export const NOVA_VENDA_NAME_MIN = 2;
export const NOVA_VENDA_NAME_MAX = 200;
export const NOVA_VENDA_NOTE_MAX = 2000;

export type NovaVendaForm = {
  name: string;
  phone: string;
  document: string;
  kind: ProposalCustomerKind;
  plan: Exclude<ProposalPlanCode, "COMPANY_LIVES">;
  lives: number;
  note: string;
};

export const EMPTY_NOVA_VENDA_FORM: NovaVendaForm = {
  name: "",
  phone: "",
  document: "",
  kind: "PERSON",
  plan: "INDIVIDUAL",
  lives: 1,
  note: "",
};

export const digitsOnly = (value: string) => value.replace(/\D/g, "");

/** Telefone brasileiro: DDD + 8 ou 9 dígitos, com ou sem o 55 na frente. */
export function phoneLooksValid(value: string): boolean {
  const digits = digitsOnly(value);
  const national = digits.length >= 12 && digits.startsWith("55") ? digits.slice(2) : digits;
  return national.length === 10 || national.length === 11;
}

/** CPF (11) ou CNPJ (14, numérico ou alfanumérico). Vazio é aceito: o campo é opcional. */
export function documentLooksValid(value: string): boolean {
  const cleaned = value.replace(/[^0-9a-zA-Z]/g, "");
  if (!cleaned) return true;
  if (cleaned.length === 11) return /^\d{11}$/.test(cleaned);
  return cleaned.length === 14;
}

export type NovaVendaErrors = Partial<Record<"name" | "phone" | "document", string>>;

export function validateNovaVenda(form: NovaVendaForm): NovaVendaErrors {
  const errors: NovaVendaErrors = {};
  const name = form.name.trim();
  if (name.length < NOVA_VENDA_NAME_MIN) errors.name = "Informe o nome do cliente.";
  else if (name.length > NOVA_VENDA_NAME_MAX) errors.name = "O nome está longo demais.";
  if (!form.phone.trim()) errors.phone = "Informe o WhatsApp do cliente.";
  else if (!phoneLooksValid(form.phone)) errors.phone = "WhatsApp inválido. Use DDD e número.";
  if (!documentLooksValid(form.document)) errors.document = "CPF ou CNPJ inválido.";
  return errors;
}

/** Plano e vidas que a cotação do servidor recebe para este formulário. */
export function quoteArgsFor(form: NovaVendaForm): {
  kind: ProposalCustomerKind;
  plan: ProposalPlanCode;
  lives: number | null;
} {
  if (form.kind === "COMPANY") {
    return { kind: "COMPANY", plan: "COMPANY_LIVES", lives: Math.max(1, form.lives) };
  }
  // Familiar com 3 vidas é a base (a cotação não recebe vidas); acima, soma as pessoas a mais.
  return {
    kind: "PERSON",
    plan: form.plan,
    lives: form.plan === "FAMILY" && form.lives > 3 ? form.lives : null,
  };
}

export type NovaVendaResultado =
  | { status: "criado"; leadId: string; whatsappValidado: boolean }
  | { status: "meu"; leadId: string }
  | { status: "outro" }
  | { status: "bloqueado" }
  | { status: "telefone_invalido" }
  | { status: "sem_funil" };

const resultadoSchema = z.discriminatedUnion("status", [
  z.object({ status: z.literal("criado"), leadId: z.uuid(), whatsappValidado: z.boolean() }),
  z.object({ status: z.literal("meu"), leadId: z.uuid() }),
  z.object({ status: z.literal("outro") }),
  z.object({ status: z.literal("bloqueado") }),
  z.object({ status: z.literal("telefone_invalido") }),
  z.object({ status: z.literal("sem_funil") }),
]);

export function parseNovaVendaResultado(raw: unknown): NovaVendaResultado | null {
  const parsed = resultadoSchema.safeParse(raw);
  return parsed.success ? parsed.data : null;
}

export const NOVA_VENDA_ERRO_PADRAO = "Não foi possível criar a venda agora. Tente de novo.";

export function novaVendaErrorMessage(error: { message?: string } | null | undefined): string {
  const message = error?.message ?? "";
  if (/vendedor_nova_venda_desligado|ainda não está ligada/i.test(message)) {
    return "Nova venda ainda não está liberada para a sua empresa.";
  }
  if (/row-level security|42501|acesso a esta empresa|permission/i.test(message)) {
    return "Sua conta não pode criar vendas neste funil.";
  }
  if (/documento_invalido/.test(message)) return "CPF ou CNPJ inválido.";
  if (/nome_invalido/.test(message)) return "Informe o nome do cliente.";
  return NOVA_VENDA_ERRO_PADRAO;
}

/** Cria o lead pela RPC `eva_vendedor_venda_criar` (a checagem de duplicado e de bloqueio é do servidor). */
export async function criarNovaVenda(
  empresaId: string,
  form: NovaVendaForm,
): Promise<NovaVendaResultado> {
  const { data, error } = await evaRpc("eva_vendedor_venda_criar", {
    p_empresa_id: empresaId,
    p_nome: form.name.trim(),
    p_telefone: form.phone.trim(),
    p_documento: form.document.trim() || null,
    p_observacao: form.note.trim() || null,
  });
  if (error) throw new Error(novaVendaErrorMessage(error));
  const result = parseNovaVendaResultado(data);
  if (!result) throw new Error(NOVA_VENDA_ERRO_PADRAO);
  return result;
}

export const MENSAGEM_JA_EXISTE = "Esse cliente já existe";
export const MENSAGEM_BLOQUEADO =
  "Este número pediu para não receber mensagens (SAIR) ou está bloqueado. Não dá para criar a venda.";
/** Aviso do lead sem conversa. */
export const avisoSemConversa = (_productLabel = "MobiMedical") =>
  "Este cliente ainda não falou com a Eva. Monte a proposta na aba Venda e envie: a Eva confirma a venda com ele no WhatsApp.";
export const AVISO_SEM_CONVERSA = avisoSemConversa();

/** Link do portal do paciente, onde o cliente aceita e paga a proposta. */
export function portalProposalLink(): string {
  return `https://${configuredPatientHost()}`;
}

/** Texto para o vendedor pedir ajuda ao supervisor sem expor nada de outro vendedor. */
export function pedidoAoSupervisorTexto(phone: string): string {
  const digits = digitsOnly(phone);
  const tail = digits.slice(-4);
  return `Oi! Tentei cadastrar um cliente novo (WhatsApp terminado em ${tail}), mas ele já existe na EVA. Pode me ajudar a atendê-lo?`;
}

// ── Passagem do formulário para a aba Venda ───────────────────────────────────────────────────
// O CPF/CNPJ nunca vai na URL nem em storage: fica só na memória da aba, por lead. O resto do pré-preenchimento (sem dado pessoal) fica no sessionStorage.
export type NovaVendaPrefill = {
  kind: ProposalCustomerKind;
  plan: Exclude<ProposalPlanCode, "COMPANY_LIVES">;
  lives: number;
  document: string;
  name: string;
  semConversa: boolean;
};

const prefillKey = (leadId: string) => `eva.nova-venda.prefill.${leadId}`;

const documentsInMemory = new Map<string, string>();

export function savePrefill(leadId: string, prefill: NovaVendaPrefill) {
  if (prefill.document) documentsInMemory.set(leadId, prefill.document);
  else documentsInMemory.delete(leadId);
  try {
    window.sessionStorage.setItem(prefillKey(leadId), JSON.stringify({ ...prefill, document: "" }));
  } catch {
    // Sem sessionStorage a aba Venda abre vazia; nada se perde.
  }
}

const prefillSchema = z.object({
  kind: z.enum(["PERSON", "COMPANY"]),
  plan: z.enum(["INDIVIDUAL", "DUAL", "FAMILY"]),
  lives: z.number().int().min(1).max(100000),
  document: z.string().max(40),
  name: z.string().max(NOVA_VENDA_NAME_MAX),
  semConversa: z.boolean(),
});

export function peekPrefill(leadId: string): NovaVendaPrefill | null {
  try {
    const raw = window.sessionStorage.getItem(prefillKey(leadId));
    if (!raw) return null;
    const parsed = prefillSchema.safeParse(JSON.parse(raw));
    return parsed.success
      ? { ...parsed.data, document: documentsInMemory.get(leadId) ?? "" }
      : null;
  } catch {
    return null;
  }
}

export function clearPrefill(leadId: string) {
  documentsInMemory.delete(leadId);
  try {
    window.sessionStorage.removeItem(prefillKey(leadId));
  } catch {
    // Nada a limpar.
  }
}
