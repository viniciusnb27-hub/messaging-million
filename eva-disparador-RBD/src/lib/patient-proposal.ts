import { z } from "zod";
import { MOBIMEDICAL_RECEPTIVE_PHONE } from "./mobimedical-contact";

/**
 * Proposta profissional (F50-P, flag eva.proposta_profissional). Tudo o que a página mostra vem
 * do banco (eva_sales_proposal_link_view): valor recalculado no servidor, regras de cobrança do
 * dono e "o que está incluso" do cadastro do plano. Este arquivo só valida e formata.
 */
export const PATIENT_PROPOSAL_PATH_PREFIX = "/proposta/";
export const PROPOSAL_TOKEN = /^[A-Za-z0-9_-]{43}$/;

export type PatientProposalState =
  | "OPEN"
  | "ACCEPTED"
  | "PAID"
  | "EXPIRED"
  | "SUPERSEDED"
  | "REVOKED"
  | "NOT_FOUND";

const text = z.string().max(2000);
const rule = z.object({ key: z.string().max(60), text });
const content = z.object({
  proposalId: z.string().uuid(),
  firstName: z.string().max(80).nullable().optional(),
  customerKind: z.enum(["PERSON", "COMPANY"]),
  planCode: z.string().max(40),
  planLabel: z.string().max(120),
  lives: z.number().int().min(1),
  livesList: z
    .array(z.object({ role: z.string().max(40), firstName: z.string().max(80).nullable() }))
    .max(1000)
    .default([]),
  unitAmountCents: z.number().int().nullable(),
  monthlyAmountCents: z.number().int().nullable(),
  priceMatches: z.boolean(),
  billingMode: z.enum(["PREPAID", "POSTPAID"]),
  included: z
    .object({
      description: text.nullable().optional(),
      items: z.array(z.string().max(300)).max(40).default([]),
    })
    .default({ description: null, items: [] }),
  rules: z.object({ items: z.array(rule).max(20) }),
  validUntil: z.string().nullable(),
  attendedBy: z.object({
    kind: z.enum(["SELLER", "EVA"]),
    firstName: z.string().max(80).nullable().optional(),
  }),
  billingAccount: z
    .object({ legalName: z.string().max(200).nullable(), cnpj: z.string().max(20).nullable() })
    .nullable()
    .optional(),
  holderCpfMasked: z.string().max(20).nullable().optional(),
  company: z
    .object({
      legalName: z.string().max(200).nullable(),
      cnpjMasked: z.string().max(24).nullable(),
    })
    .nullable()
    .optional(),
  termsVersionId: z.string().max(80).nullable(),
  termsPath: z.string().max(40),
  privacyPath: z.string().max(40),
});
const view = z.object({
  state: z.enum(["OPEN", "ACCEPTED", "PAID", "EXPIRED", "SUPERSEDED", "REVOKED", "NOT_FOUND"]),
  nextToken: z.string().regex(PROPOSAL_TOKEN).nullable().optional(),
  content: content.optional(),
  contentSha256: z
    .string()
    .regex(/^[0-9a-f]{64}$/)
    .optional(),
  acceptedAt: z.string().nullable().optional(),
  supportWhatsapp: z
    .string()
    .regex(/^\d{10,15}$/)
    .nullable()
    .optional(),
});

export type PatientProposalContent = z.infer<typeof content>;
export type PatientProposalView = z.infer<typeof view>;

/** Valida a resposta do banco; formato inesperado = null (a página mostra o erro). */
export function parsePatientProposalView(value: unknown): PatientProposalView | null {
  // Token desconhecido: nada além do estado chega à página.
  const state = (value as { state?: unknown } | null)?.state;
  if (state === "NOT_FOUND") return { state: "NOT_FOUND" };
  const parsed = view.safeParse(value);
  return parsed.success ? parsed.data : null;
}

export function proposalTokenFromPath(pathname: string): string | null {
  if (!pathname.startsWith(PATIENT_PROPOSAL_PATH_PREFIX)) return null;
  const token = pathname.slice(PATIENT_PROPOSAL_PATH_PREFIX.length).replace(/\/+$/, "");
  return PROPOSAL_TOKEN.test(token) ? token : null;
}

export function formatProposalCents(cents: number | null | undefined): string {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(
    (cents ?? 0) / 100,
  );
}

export function formatProposalDate(isoDate: string | null | undefined): string {
  if (!isoDate) return "";
  const [year, month, day] = isoDate.slice(0, 10).split("-");
  return year && month && day ? `${day}/${month}/${year}` : "";
}

/** "Tenho dúvidas": a conversa da proposta (chip da empresa) ou o canal receptivo oficial. */
export function proposalQuestionsUrl(supportWhatsapp: string | null | undefined): string {
  const phone = supportWhatsapp && /^\d{10,15}$/.test(supportWhatsapp) ? supportWhatsapp : null;
  return `https://wa.me/${phone ?? MOBIMEDICAL_RECEPTIVE_PHONE}?text=${encodeURIComponent(
    "Olá! Tenho uma dúvida sobre a minha proposta da MobiMedical.",
  )}`;
}

// A pessoa clicou em "Aceitar e pagar" sem estar logada: guardamos só o token para voltar à
// proposta depois do login (CPF + código no WhatsApp). O aceite é pedido de novo na volta.
const PENDING_KEY = "mobimedical-proposal-pending";

export function rememberPendingProposal(token: string) {
  try {
    window.sessionStorage.setItem(PENDING_KEY, token);
  } catch {
    /* Armazenamento indisponível: a pessoa volta pelo link do WhatsApp. */
  }
}

export function takePendingProposal(): string | null {
  try {
    const token = window.sessionStorage.getItem(PENDING_KEY);
    window.sessionStorage.removeItem(PENDING_KEY);
    return token && PROPOSAL_TOKEN.test(token) ? token : null;
  } catch {
    return null;
  }
}

/** Código de recusa do aceite em português, sem detalhe técnico. */
export function proposalAcceptErrorMessage(code: string): string {
  if (code === "sales_proposal_content_changed" || code === "sales_proposal_price_mismatch")
    return "A proposta mudou desde que você abriu a página. Recarregue para ver a versão atual.";
  if (code === "terms_version_changed" || code === "patient_terms_version_mismatch")
    return "Os Termos de Uso foram atualizados. Recarregue a página para ler a versão atual.";
  if (code === "patient_terms_acceptance_required")
    return "Antes de aceitar, leia e aceite os Termos de Uso no portal.";
  if (code === "sales_proposal_unavailable" || code === "sales_proposal_lead_mismatch")
    return "Esta proposta é para outro CPF. Entre com o CPF do titular ou fale com a equipe.";
  if (code === "sales_proposal_family_lives_unavailable")
    return "O plano Familiar do portal vai até 5 vidas. Fale com a equipe para ajustar a proposta.";
  if (code.startsWith("sales_proposal_link_"))
    return "Esta proposta não está mais disponível para aceite. Recarregue a página.";
  if (code === "authentication_required") return "Sua sessão terminou. Entre de novo para aceitar.";
  return "Não foi possível registrar o aceite agora. Tente novamente em instantes.";
}
