import { rawRpc } from "@/integrations/supabase/rpc";
import {
  RPC,
  VENDER_PRODUCT_CODES,
  VENDER_PRODUCT_LABEL,
  fieldMissionTodaySchema,
  fieldSalesTodaySchema,
  fieldWhatsappHref,
  type FieldMissionToday,
  type FieldSalesToday,
  type FirstContactResult,
  type VenderProductCode,
  type VisitStatus,
} from "@/lib/eva/vender/contract";
import { fetchHandoffBriefs, type HandoffBrief } from "@/lib/eva/seller-handoff-client";
import { MOBIMEDICAL_RECEPTIVE_PHONE } from "@/lib/mobimedical-contact";
import { z } from "zod";

/**
 * Cliente do modo Campo (vendedor externo, porta a porta). As RPCs `eva_field_*` nascem na
 * frente E2: se ainda não existirem, falharem ou voltarem `enabled=false`, a tela mostra
 * "Você não tem missão hoje" e nunca um erro. Só falha de rede vira erro (aviso "Sem internet").
 * Preço, comissão e regra de negócio são do servidor; aqui só se apresenta.
 */

export const CAMPO_SEM_INTERNET = "Sem internet. Tente de novo";

export class CampoOfflineError extends Error {
  constructor() {
    super(CAMPO_SEM_INTERNET);
    this.name = "CampoOfflineError";
  }
}

export const EMPTY_FIELD_MISSION: FieldMissionToday = { enabled: false, mission: null, visits: [] };
export const EMPTY_FIELD_SALES: FieldSalesToday = {
  enabled: false,
  items: [],
  commissionForecastCents: null,
};

type RpcErrorLike = { message?: string } | null;

const NETWORK_ERROR = /failed to fetch|networkerror|network request failed|load failed|offline/i;

/** Falha de rede (sem conexão), diferente de a RPC ainda não existir ou negar acesso. */
export function isNetworkFailure(error: RpcErrorLike | unknown): boolean {
  if (typeof navigator !== "undefined" && navigator.onLine === false) return true;
  const message = (error as RpcErrorLike)?.message ?? (error instanceof Error ? error.message : "");
  return NETWORK_ERROR.test(String(message ?? ""));
}

async function call(name: string, args: Record<string, unknown>) {
  try {
    return await rawRpc(name, args);
  } catch (cause) {
    if (isNetworkFailure(cause)) throw new CampoOfflineError();
    return {
      data: null,
      error: { message: cause instanceof Error ? cause.message : "rpc_failed" },
    };
  }
}

/** Missão e visitas de hoje. Sem missão, RPC ausente ou desligada: `enabled=false`. */
export async function fetchFieldMissionToday(empresaId: string): Promise<FieldMissionToday> {
  const { data, error } = await call(RPC.fieldMissionToday, { p_empresa_id: empresaId });
  if (error) {
    if (isNetworkFailure(error)) throw new CampoOfflineError();
    return EMPTY_FIELD_MISSION;
  }
  const parsed = fieldMissionTodaySchema.safeParse(data);
  if (!parsed.success || !parsed.data.enabled || !parsed.data.mission) return EMPTY_FIELD_MISSION;
  return parsed.data;
}

/** Vendas de hoje e comissão prevista (o cálculo é do servidor). */
export async function fetchFieldSalesToday(empresaId: string): Promise<FieldSalesToday> {
  const { data, error } = await call(RPC.fieldSalesToday, { p_empresa_id: empresaId });
  if (error) {
    if (isNetworkFailure(error)) throw new CampoOfflineError();
    return EMPTY_FIELD_SALES;
  }
  const parsed = fieldSalesTodaySchema.safeParse(data);
  return parsed.success && parsed.data.enabled ? parsed.data : EMPTY_FIELD_SALES;
}

export const CAMPO_ERRO_PADRAO = "Não foi possível salvar agora. Tente de novo.";

function failure(error: RpcErrorLike): Error {
  if (isNetworkFailure(error)) return new CampoOfflineError();
  return new Error(CAMPO_ERRO_PADRAO);
}

/** Status da visita em um toque. */
export async function setFieldVisitStatus(
  empresaId: string,
  visitId: string,
  status: VisitStatus,
): Promise<void> {
  const { error } = await call(RPC.fieldVisitSetStatus, {
    p_empresa_id: empresaId,
    p_visit_id: visitId,
    p_status: status,
  });
  if (error) throw failure(error);
}

export type FieldPosition = { lat: number; lng: number };

/** Check-in "Estou em campo". A posição é opcional e só vai quando o vendedor deixou. */
export async function fieldCheckin(
  empresaId: string,
  missionId: string,
  position: FieldPosition | null,
): Promise<void> {
  const { error } = await call(RPC.fieldCheckin, {
    p_empresa_id: empresaId,
    p_mission_id: missionId,
    p_lat: position?.lat ?? null,
    p_lng: position?.lng ?? null,
  });
  if (error) throw failure(error);
}

/** Código curto do vendedor (6 caracteres A-Z e 0-9) e, se o servidor informar, o chip comercial. */
const sellerCodeSchema = z.union([
  z.string(),
  z.object({ code: z.string(), chip: z.string().nullish() }),
]);
export type FieldSellerCode = { code: string; chipDigits: string | null };

const CODE_PATTERN = /^[A-Z0-9]{6}$/;

export async function fetchFieldSellerCode(): Promise<FieldSellerCode | null> {
  const { data, error } = await call("eva_field_seller_code", {});
  if (error) {
    if (isNetworkFailure(error)) throw new CampoOfflineError();
    return null;
  }
  const parsed = sellerCodeSchema.safeParse(data);
  if (!parsed.success) return null;
  const code = (typeof parsed.data === "string" ? parsed.data : parsed.data.code).toUpperCase();
  if (!CODE_PATTERN.test(code)) return null;
  const chip = typeof parsed.data === "string" ? null : (parsed.data.chip ?? null);
  const digits = chip ? chip.replace(/\D/g, "") : "";
  return { code, chipDigits: digits.length >= 12 ? digits : null };
}

/**
 * Número do chip comercial que recebe o QR "Fale com a Eva". O front só conhece com segurança o
 * canal receptivo público da MobiMedical; para os demais produtos o número precisa vir do
 * servidor (`eva_field_seller_code`). Sem número, o QR daquele produto não aparece.
 */
export function fieldChipDigits(
  productCode: VenderProductCode,
  fromServer: string | null,
): string | null {
  if (fromServer) return fromServer;
  return productCode === "MOBIMEDICAL" ? MOBIMEDICAL_RECEPTIVE_PHONE : null;
}

/** Link do QR (o mesmo texto do contrato) ou null quando falta número ou código. */
export function fieldQrLink(
  productCode: VenderProductCode,
  seller: FieldSellerCode | null,
): string | null {
  if (!seller) return null;
  const chip = fieldChipDigits(productCode, seller.chipDigits);
  if (!chip) return null;
  return fieldWhatsappHref(chip, VENDER_PRODUCT_LABEL[productCode], seller.code);
}

/** Produtos da missão em formato do contrato; ignora o que a tela não conhece. */
export function missionProducts(codes: readonly string[]): VenderProductCode[] {
  return VENDER_PRODUCT_CODES.filter((code) => codes.includes(code));
}

// ── Atalhos de um toque ─────────────────────────────────────────────────────────────────────
export const visitRouteHref = (address: string) =>
  `https://www.google.com/maps/dir/?api=1&destination=${encodeURIComponent(address)}`;

function brDigits(value: string): string {
  const digits = value.replace(/\D/g, "");
  if (digits.length === 10 || digits.length === 11) return `55${digits}`;
  return digits;
}

export function visitCallHref(number: string | null): string | null {
  const digits = number ? brDigits(number) : "";
  return digits.length >= 12 ? `tel:+${digits}` : null;
}

export function visitWhatsappHref(number: string | null): string | null {
  const digits = number ? brDigits(number) : "";
  return digits.length >= 12 && digits.length <= 13 ? `https://wa.me/${digits}` : null;
}

export function formatCents(cents: number): string {
  return new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(cents / 100);
}

// ── Anotar lead (nome e WhatsApp, origem "pap") ─────────────────────────────────────────────
const leadNoteResultSchema = z.object({ status: z.string(), leadId: z.string().optional() });

export type FieldLeadNoteResult = "criado" | "ja_existe" | "bloqueado" | "invalido";

/** Anota um lead da rua; a checagem de duplicado e de bloqueio é do servidor. */
export async function noteFieldLead(
  empresaId: string,
  input: { name: string; phone: string },
): Promise<FieldLeadNoteResult> {
  const { data, error } = await call(RPC.vendedorVendaCriar, {
    p_empresa_id: empresaId,
    p_nome: input.name.trim(),
    p_telefone: input.phone.trim(),
    p_documento: null,
    p_observacao: null,
    p_origem: "pap",
  });
  if (error) throw failure(error);
  const parsed = leadNoteResultSchema.safeParse(data);
  if (!parsed.success) throw new Error(CAMPO_ERRO_PADRAO);
  switch (parsed.data.status) {
    case "criado":
      return "criado";
    case "meu":
    case "outro":
      return "ja_existe";
    case "bloqueado":
      return "bloqueado";
    default:
      return "invalido";
  }
}

// ── Rascunho local (sem conexão) ────────────────────────────────────────────────────────────
export type FieldLeadDraft = { name: string; phone: string };
const DRAFT_KEY = "eva.campo.lead-rascunho";

const draftSchema = z.object({ name: z.string(), phoneLast4: z.string().max(4).optional() });

function readStoredDraft(): z.infer<typeof draftSchema> | null {
  try {
    const raw = window.sessionStorage.getItem(DRAFT_KEY);
    const parsed = draftSchema.safeParse(raw ? JSON.parse(raw) : null);
    return parsed.success ? parsed.data : null;
  } catch {
    return null;
  }
}

/** Só o nome volta: o telefone completo nunca fica no navegador e é digitado de novo. */
export function loadFieldLeadDraft(): FieldLeadDraft {
  return { name: readStoredDraft()?.name ?? "", phone: "" };
}

/** Últimos 4 dígitos do telefone do rascunho, só para lembrar o vendedor de qual contato era. */
export function loadFieldLeadPhoneHint(): string {
  return readStoredDraft()?.phoneLast4 ?? "";
}

export function saveFieldLeadDraft(draft: FieldLeadDraft) {
  try {
    if (!draft.name && !draft.phone) {
      window.sessionStorage.removeItem(DRAFT_KEY);
    } else {
      const phoneLast4 = draft.phone.replace(/D/g, "").slice(-4);
      window.sessionStorage.setItem(DRAFT_KEY, JSON.stringify({ name: draft.name, phoneLast4 }));
    }
  } catch {
    // Sem sessionStorage o rascunho só vale enquanto a tela está aberta.
  }
}

export function clearFieldLeadDraft() {
  saveFieldLeadDraft({ name: "", phone: "" });
}

// ── Status ao vivo da venda na porta ────────────────────────────────────────────────────────
/** Etapas depois que o vendedor sobe a venda: a Eva confirma sozinha com o cliente pelo WhatsApp. */
export const SALE_STAGE_LABELS = [
  "Venda criada",
  "Proposta enviada, a Eva está confirmando com o cliente",
  "Cliente confirmou",
  "Pago",
] as const;
export type SaleStage = 0 | 1 | 2 | 3;

/** Etapa mais avançada que a ficha do lead (proposta, pagamento e conversa) já mostra. */
export function deriveSaleStage(brief: HandoffBrief | null | undefined): SaleStage {
  if (!brief) return 0;
  const { proposal, payment } = brief;
  if (payment?.firstInstallmentStatus === "paid" || (payment?.paidInstallments ?? 0) > 0) return 3;
  if (proposal?.status === "ACCEPTED" || proposal?.status === "CONFIRMED") return 2;
  if (proposal?.status === "SENT") return 1;
  return 0;
}

/** O QR "Fale com a Eva" só sobe em destaque quando a confirmação automática não vai sair. */
export function shouldHighlightQr(
  status: FirstContactResult["status"] | null | undefined,
): boolean {
  return status === "disabled" || status === "opted_out";
}

export async function fetchSaleStage(empresaId: string, leadId: string): Promise<SaleStage> {
  try {
    const briefs = await fetchHandoffBriefs(empresaId, [leadId]);
    return deriveSaleStage(briefs.get(leadId));
  } catch (cause) {
    if (isNetworkFailure(cause)) throw new CampoOfflineError();
    throw cause;
  }
}

/** Texto do convite para mandar o link por outro canal (o mesmo do QR). */
export function inviteText(link: string): string {
  return `Oi! Fale com a Eva para confirmar a sua compra: ${link}`;
}
