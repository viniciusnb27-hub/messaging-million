// Passagem de uso único do pré-cadastro do site para o cadastro do portal (crm-inbound-lead).
// Lógica sem Deno nem Supabase: o cliente do banco entra por parâmetro (testável no Vitest).
//
// Contrato (20261031150000): o site pede com portal_handoff: true. Só lead de pessoa (pessoa física
// ou MEI, os públicos do site que vão ao portal do paciente) com nome e celular canônico (55 + DDD
// + 9 dígitos) desta própria entrada leva passagem. A Edge sorteia 32 bytes, o banco guarda só o
// SHA-256 e o token volta uma vez, só na resposta ao site. Falha aqui nunca derruba o lead.

export const PORTAL_HANDOFF_AUDIENCES: ReadonlySet<string> = new Set(["pessoa", "mei"]);
const CANONICAL_MOBILE = /^55[1-9]{2}9\d{8}$/;

export type PortalHandoffRequest = { name: string; phone: string };
export type PortalHandoff = { token: string; expires_at: string };
export type PortalHandoffRpc = (
  fn: "eva_portal_handoff_issue",
  args: {
    p_empresa_id: string;
    p_lead_id: string;
    p_token_sha256: string;
    p_display_name: string;
    p_phone: string;
  },
) => PromiseLike<{ data: unknown; error: unknown }>;

/**
 * O que a passagem guarda, ou null quando este pedido não leva passagem. Usa só o que o site mandou
 * neste pedido (nome digitado e telefone canônico), nunca o que já estava no lead.
 */
export function portalHandoffRequest(input: {
  portal_handoff?: boolean;
  name?: string;
  canonicalPhone: string | null;
  metadata: Record<string, unknown>;
}): PortalHandoffRequest | null {
  if (input.portal_handoff !== true) return null;
  const audience = input.metadata.audience;
  if (typeof audience !== "string" || !PORTAL_HANDOFF_AUDIENCES.has(audience)) return null;
  const name = (input.name ?? "").trim().replace(/\s+/g, " ");
  if (name.length < 3 || name.length > 160 || !/\p{L}/u.test(name)) return null;
  const phone = input.canonicalPhone ?? "";
  if (!CANONICAL_MOBILE.test(phone)) return null;
  return { name, phone };
}

function base64Url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** 32 bytes aleatórios em base64url (43 caracteres), o mesmo formato que o BFF do paciente aceita. */
export function newPortalHandoffToken(): string {
  return base64Url(crypto.getRandomValues(new Uint8Array(32)));
}

/** SHA-256 em hexadecimal do texto do token (igual a hashBrowserToken do BFF). */
export async function portalHandoffTokenHash(token: string): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(token));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

// Log de falha em três partes, sem token, nome nem telefone.
function logNotIssued(code: string, message: string, leadId: string) {
  console.warn(
    JSON.stringify({
      event: "crm_inbound_lead_portal_handoff_not_issued",
      code,
      message,
      context: { lead_id: leadId },
    }),
  );
}

/** Emite a passagem do lead. Qualquer falha vira log e null: o lead segue sem passagem. */
export async function issuePortalHandoff(
  rpc: PortalHandoffRpc,
  empresaId: string,
  leadId: string,
  request: PortalHandoffRequest,
): Promise<PortalHandoff | null> {
  try {
    const token = newPortalHandoffToken();
    const { data, error } = await rpc("eva_portal_handoff_issue", {
      p_empresa_id: empresaId,
      p_lead_id: leadId,
      p_token_sha256: await portalHandoffTokenHash(token),
      p_display_name: request.name,
      p_phone: request.phone,
    });
    if (error) {
      logNotIssued(
        "crm_inbound_lead_portal_handoff_rpc_failed",
        "Não emiti a passagem para o portal porque o banco recusou ou não respondeu; o lead foi gravado normalmente.",
        leadId,
      );
      return null;
    }
    const result = (data ?? {}) as { issued?: unknown; expiresAt?: unknown; reason?: unknown };
    if (result.issued !== true || typeof result.expiresAt !== "string") {
      const reason =
        typeof result.reason === "string" && /^[A-Z_]{1,40}$/.test(result.reason)
          ? result.reason.toLowerCase()
          : "refused";
      logNotIssued(
        `crm_inbound_lead_portal_handoff_${reason}`,
        "Não emiti a passagem para o portal porque o lead ou a empresa não podem recebê-la; o lead foi gravado normalmente.",
        leadId,
      );
      return null;
    }
    return { token, expires_at: result.expiresAt };
  } catch {
    logNotIssued(
      "crm_inbound_lead_portal_handoff_exception",
      "Não emiti a passagem para o portal por uma falha inesperada; o lead foi gravado normalmente.",
      leadId,
    );
    return null;
  }
}
