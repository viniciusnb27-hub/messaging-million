// Lead do Instagram/Facebook direto para a Eva (F15, marco 40). Lógica pura, sem Deno nem
// Supabase: a Edge meta-social-webhook injeta o gate, o Graph e o envio ao inbound.
// Lead Ads entram por eva_lead_intake_submit; mensagem direta (DM) entra pelo crm-inbound-lead
// existente (HMAC do inbound). Tudo atrás da flag eva.meta_social_inbound (desligada): sem a flag
// o webhook responde 404 antes de qualquer conferência.

import { hmacSha256Hex, timingSafeEqualText } from "./hash.ts";
import {
  leadgenChanges,
  metaLeadPayload,
  verifyMetaSignature,
  type LogFn,
  type MetaLeadDetails,
  type RpcClient,
  type SubmitResult,
} from "./lead-intake.ts";
import { canonicalBrazilianWhatsAppPhone } from "./phone.ts";

export type Platform = "instagram" | "facebook";
export type SocialGate = { enabled: boolean; source_key?: string; empresa_id?: string };
export type SocialLeadDetails = MetaLeadDetails & { platform?: string; is_organic?: boolean };

export type MessagingEvent = {
  platform: Platform;
  page_id: string;
  sender_id: string;
  mid: string;
  text: string;
  referral: { ad_id: string | null; ref: string | null } | null;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

const clip = (value: unknown, max: number): string | null =>
  typeof value === "string" || typeof value === "number"
    ? String(value).replace(/\s+/g, " ").trim().slice(0, max) || null
    : null;

/** "ig" e "instagram" são Instagram; qualquer outro valor do Meta é Facebook. */
export function platformOf(value: unknown): Platform {
  const v = String(value ?? "").toLowerCase();
  return v === "ig" || v === "instagram" ? "instagram" : "facebook";
}

/** Mensagens diretas recebidas (object instagram ou page). Eco das nossas respostas é ignorado. */
export function messagingEvents(payload: unknown): MessagingEvent[] {
  if (!isRecord(payload) || !Array.isArray(payload.entry)) return [];
  const platform: Platform = payload.object === "instagram" ? "instagram" : "facebook";
  const out: MessagingEvent[] = [];
  for (const entry of payload.entry) {
    if (!isRecord(entry) || !Array.isArray(entry.messaging)) continue;
    const pageId = clip(entry.id, 64);
    if (!pageId) continue;
    for (const item of entry.messaging) {
      if (!isRecord(item) || !isRecord(item.sender) || !isRecord(item.message)) continue;
      if (item.message.is_echo === true) continue;
      const senderId = clip(item.sender.id, 64);
      const mid = clip(item.message.mid, 200);
      if (!senderId || !mid || senderId === pageId) continue;
      const referral = isRecord(item.referral)
        ? item.referral
        : isRecord(item.message.referral)
          ? item.message.referral
          : null;
      out.push({
        platform,
        page_id: pageId,
        sender_id: senderId,
        mid,
        text: clip(item.message.text, 1000) ?? "",
        referral: referral
          ? { ad_id: clip(referral.ad_id, 64), ref: clip(referral.ref, 200) }
          : null,
      });
    }
  }
  return out;
}

const EMAIL = /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/;
const PHONE = /(?:\+?55[\s.-]?)?\(?\d{2}\)?[\s.-]?9?\d{4}[\s.-]?\d{4}/;

/** Telefone BR (canônico 55+DDD+número) e e-mail que a pessoa escreveu na conversa. */
export function contactFromText(value: string): { phone?: string; email?: string } {
  const out: { phone?: string; email?: string } = {};
  const email = EMAIL.exec(value)?.[0];
  if (email) out.email = email.toLowerCase();
  const rawPhone = PHONE.exec(value)?.[0];
  const phone = rawPhone ? canonicalBrazilianWhatsAppPhone(rawPhone) : null;
  if (phone) out.phone = phone;
  return out;
}

/** Corpo do crm-inbound-lead para uma DM com contato. Origem e UTM vão em source e metadata. */
export function dmInboundBody(
  event: MessagingEvent,
  contact: { phone?: string; email?: string },
): Record<string, unknown> {
  const paid = event.referral?.ad_id != null;
  return {
    external_id: `meta-dm:${event.platform}:${event.sender_id}`,
    ...(contact.phone ? { phone: contact.phone } : {}),
    ...(contact.email ? { email: contact.email } : {}),
    source: event.platform === "instagram" ? "instagram_dm" : "facebook_dm",
    tags: [event.platform === "instagram" ? "instagram" : "facebook", "contato_nao_confirmado"],
    // Número escrito numa DM não é confirmado (pode ser de terceiro): fica "unknown" e nunca conta
    // como WhatsApp validado nem autoriza primeiro contato ativo até a pessoa escrever no WhatsApp.
    preferences: { whatsapp: "unknown" },
    metadata: {
      utm_source: event.platform,
      utm_medium: paid ? "paid_social" : "dm",
      ...(event.referral?.ref ? { utm_campaign: event.referral.ref } : {}),
      ...(event.referral?.ad_id ? { utm_content: event.referral.ad_id } : {}),
      meta_page_id: event.page_id,
      meta_sender_id: event.sender_id,
      meta_mid: event.mid,
      contact_confirmed: false,
      contact_source: "dm_text",
    },
  };
}

/** Assinatura do inbound: HMAC-SHA256(`${timestamp}.${corpo}`) em hex (igual ao crm-inbound-lead). */
export function signInbound(secret: string, timestamp: string, raw: string): Promise<string> {
  return hmacSha256Hex(secret, `${timestamp}.${raw}`);
}

/** Lead Ads: mesmo payload do meta-leads-webhook, com a plataforma real (Instagram ou Facebook). */
export function socialLeadPayload(
  change: Parameters<typeof metaLeadPayload>[0],
  details: SocialLeadDetails,
): Record<string, unknown> {
  const platform = platformOf(details.platform);
  return {
    ...metaLeadPayload(change, details),
    utm_source: platform,
    utm_medium: details.is_organic === true ? "organic_social" : "paid_social",
  };
}

/** Comparação em tempo constante (o tamanho do token não é segredo). */
export const constantTimeEqual = timingSafeEqualText;

const GATE_CACHE_MS = 60_000;
const MAX_BODY_BYTES = 256 * 1024;

export type MetaSocialDeps = {
  /** Limite de leads por remetente e dia. false = passou do limite. */
  dmAllow: (empresaId: string, senderId: string) => Promise<boolean>;
  now?: () => number;
  /** null no p_ids = existe alguma fonte com a flag ligada. null de retorno = banco indisponível. */
  gate: (ids: string[] | null) => Promise<SocialGate | null>;
  client: () => RpcClient | null;
  verifyToken: string | null;
  appSecret: string | null;
  fetchLead: (leadgenId: string) => Promise<SocialLeadDetails | null>;
  /** Envia ao crm-inbound-lead (assinado pela Edge). Devolve o status HTTP. */
  postInbound: (
    empresaId: string,
    idempotencyKey: string,
    body: Record<string, unknown>,
  ) => Promise<number>;
  log: LogFn;
};

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

export function createMetaSocialHandler(deps: MetaSocialDeps) {
  // Cache curto do gate geral: requisição anônima não pode gerar 1 consulta ao banco por tentativa.
  let cache: { value: SocialGate; until: number } | null = null;
  return async (req: Request): Promise<Response> => {
    // Flag desligada: o endpoint não existe (404), para GET e POST, antes de qualquer conferência.
    const now = (deps.now ?? Date.now)();
    if (!cache || cache.until <= now) {
      const fresh = await deps.gate(null);
      cache = fresh ? { value: fresh, until: now + GATE_CACHE_MS } : null;
    }
    const open = cache?.value ?? null;
    if (!open) return json(503, { ok: false, error: "unavailable" });
    if (!open.enabled) return json(404, { ok: false, error: "not_found" });

    const url = new URL(req.url);
    if (req.method === "GET") {
      const token = url.searchParams.get("hub.verify_token") ?? "";
      const challenge = url.searchParams.get("hub.challenge") ?? "";
      if (
        url.searchParams.get("hub.mode") === "subscribe" &&
        deps.verifyToken &&
        constantTimeEqual(token, deps.verifyToken) &&
        /^[0-9A-Za-z_-]{1,128}$/.test(challenge)
      ) {
        return new Response(challenge, { status: 200, headers: { "Content-Type": "text/plain" } });
      }
      return json(403, { ok: false, error: "verification_failed" });
    }
    if (req.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" });
    if (!deps.appSecret) return json(503, { ok: false, error: "not_configured" });

    const declared = Number(req.headers.get("content-length") ?? 0);
    if (Number.isFinite(declared) && declared > MAX_BODY_BYTES) {
      return json(413, { ok: false, error: "too_large" });
    }
    const raw = await req.text();
    if (new TextEncoder().encode(raw).length > 256 * 1024) {
      return json(413, { ok: false, error: "too_large" });
    }
    if (!(await verifyMetaSignature(raw, req.headers.get("x-hub-signature-256"), deps.appSecret))) {
      deps.log({ event: "meta_social_signature_invalid" });
      return json(401, { ok: false, error: "invalid_signature" });
    }
    let payload: unknown;
    try {
      payload = JSON.parse(raw);
    } catch {
      return json(400, { ok: false, error: "invalid_body" });
    }

    let transientFailure = false;

    for (const change of leadgenChanges(payload)) {
      try {
        const gate = await deps.gate(change.page_id ? [change.page_id] : []);
        if (!gate) throw new Error("gate_failed");
        if (!gate.enabled || !gate.source_key) {
          deps.log({ event: "meta_social_skipped", kind: "lead_ads", reason: "source_disabled" });
          continue;
        }
        const client = deps.client();
        if (!client) throw new Error("client_unavailable");
        const details = await deps.fetchLead(change.leadgen_id);
        if (!details) throw new Error("lead_fetch_failed");
        const { data, error } = await client.rpc("eva_lead_intake_submit", {
          p_source_key: gate.source_key,
          p_capture_kind: "meta_lead_ads",
          p_payload: socialLeadPayload(change, details),
          p_ip_hash: null,
        });
        if (error || !isRecord(data)) throw new Error("lead_submit_failed");
        const result = data as SubmitResult;
        deps.log({
          event: "meta_social_submit",
          kind: "lead_ads",
          platform: platformOf(details.platform),
          accepted: result.accepted,
          code: result.code ?? null,
          replay: result.replay ?? false,
        });
      } catch (error) {
        transientFailure = true;
        deps.log({
          event: "meta_social_failed",
          kind: "lead_ads",
          reason: String((error as Error)?.message ?? error),
        });
      }
    }

    for (const message of messagingEvents(payload)) {
      try {
        const gate = await deps.gate([message.page_id]);
        if (!gate) throw new Error("gate_failed");
        if (!gate.enabled || !gate.empresa_id) {
          deps.log({ event: "meta_social_skipped", kind: "dm", reason: "source_disabled" });
          continue;
        }
        const contact = contactFromText(message.text);
        if (!contact.phone && !contact.email) {
          // O Instagram/Facebook não entrega telefone: sem contato escrito na conversa não há lead.
          deps.log({ event: "meta_social_skipped", kind: "dm", reason: "no_contact" });
          continue;
        }
        if (!(await deps.dmAllow(gate.empresa_id, message.sender_id))) {
          deps.log({ event: "meta_social_skipped", kind: "dm", reason: "sender_daily_limit" });
          continue;
        }
        const status = await deps.postInbound(
          gate.empresa_id,
          `metadm:${message.mid}`.slice(0, 160),
          dmInboundBody(message, contact),
        );
        if (status >= 500 || status === 429) throw new Error(`inbound_http_${status}`);
        deps.log({ event: "meta_social_submit", kind: "dm", platform: message.platform, status });
      } catch (error) {
        transientFailure = true;
        deps.log({
          event: "meta_social_failed",
          kind: "dm",
          reason: String((error as Error)?.message ?? error),
        });
      }
    }
    // Falha temporária: o Meta reenvia; as duas entradas são idempotentes (leadgen_id / mid).
    return transientFailure ? json(500, { ok: false, error: "retry" }) : json(200, { ok: true });
  };
}
