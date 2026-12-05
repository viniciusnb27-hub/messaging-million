// Link do portal mandado no WhatsApp (marcador OPEN_EVA_PATIENT_REGISTRATION) com a mesma
// passagem de uso único do pré-cadastro do site (20261031150000, issuePortalHandoff): o link abre
// /login?cadastro=1#h=<token> e o cadastro começa com o nome e o celular desta conversa.
// Atrás da flag eva.portal_handoff_whatsapp (DESLIGADA). Flag desligada, leitura da flag com erro,
// lead ausente, nome ou celular inválidos ou banco recusando: null, e quem chama manda o link de
// hoje. Sem Deno: o cliente do banco entra por parâmetro (testável no Vitest). Nunca loga token,
// nome nem telefone.
import { issuePortalHandoff, type PortalHandoffRpc } from "./crm-inbound-lead-portal-handoff.ts";

export const PORTAL_HANDOFF_WHATSAPP_FLAG = "eva.portal_handoff_whatsapp";
const CANONICAL_MOBILE = /^55[1-9]{2}9\d{8}$/;

type RpcResult = PromiseLike<{ data: unknown; error: unknown }>;
export type WhatsAppPortalHandoffDeps = {
  /** supabase.rpc, com o service role. */
  rpc: (fn: string, args: Record<string, unknown>) => RpcResult;
  /** Lead da conversa nesta empresa (crm_leads por conversation_id e empresa_id). */
  findLead: (
    empresaId: string,
    conversationId: string,
  ) => PromiseLike<{ id: string; contact_name: string | null } | null>;
  log: (event: string, fields: Record<string, unknown>) => void;
};
export type WhatsAppPortalHandoffInput = {
  empresaId: string | null;
  conversationId: string;
  /** Número do WhatsApp desta conversa, já em 55 + DDD + 9 dígitos (ou null). */
  canonicalPhone: string | null;
  /** Nome da conversa, usado só quando o lead não tem nome. */
  conversationName: string | null;
  origin: string;
};

/** Lê a flag na resposta de eva_admin_feature_flag_status (override da empresa ou padrão). */
export function portalHandoffWhatsAppFlagOn(status: unknown): boolean {
  const flags = (status as { flags?: unknown } | null)?.flags;
  if (!Array.isArray(flags)) return false;
  const entry = flags.find(
    (item) => (item as { flagKey?: unknown } | null)?.flagKey === PORTAL_HANDOFF_WHATSAPP_FLAG,
  ) as { enabled?: unknown } | undefined;
  return entry?.enabled === true;
}

function displayName(raw: string | null | undefined): string | null {
  const name = (raw ?? "").trim().replace(/\s+/g, " ");
  if (name.length < 3 || name.length > 160 || !/\p{L}/u.test(name)) return null;
  return name;
}

/** Link com a passagem, ou null para o chamador mandar o link de hoje. Nunca lança. */
export async function issueWhatsAppPortalHandoffLink(
  deps: WhatsAppPortalHandoffDeps,
  input: WhatsAppPortalHandoffInput,
): Promise<string | null> {
  const skip = (reason: string) => {
    deps.log("whatsapp_portal_handoff_skipped", {
      conversation_id: input.conversationId,
      reason,
    });
    return null;
  };
  try {
    if (!input.empresaId) return null;
    const { data: status, error: flagError } = await deps.rpc("eva_admin_feature_flag_status", {
      p_empresa_id: input.empresaId,
    });
    if (flagError || !portalHandoffWhatsAppFlagOn(status)) return null;
    const phone = input.canonicalPhone ?? "";
    if (!CANONICAL_MOBILE.test(phone)) return skip("phone_not_mobile");
    const lead = await deps.findLead(input.empresaId, input.conversationId);
    if (!lead?.id) return skip("no_lead");
    const name = displayName(lead.contact_name) ?? displayName(input.conversationName);
    if (!name) return skip("no_name");
    const handoff = await issuePortalHandoff(
      deps.rpc as unknown as PortalHandoffRpc,
      input.empresaId,
      lead.id,
      { name, phone },
    );
    if (!handoff) return skip("not_issued");
    deps.log("whatsapp_portal_handoff_issued", {
      conversation_id: input.conversationId,
      lead_id: lead.id,
    });
    return `${input.origin}/login?cadastro=1#h=${handoff.token}`;
  } catch {
    return skip("exception");
  }
}
