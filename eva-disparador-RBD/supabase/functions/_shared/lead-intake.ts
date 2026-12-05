// Captação de leads (site, landing page, Meta Lead Ads, link de WhatsApp).
// Lógica pura, sem Deno nem Supabase: as Edges lead-intake e meta-leads-webhook
// injetam o cliente RPC. Tudo atrás das flags eva.lead_capture_ads e
// eva.ad_lead_approach (banco), desligadas por padrão.

import { hmacSha256Hex, sha256Hex, timingSafeEqualText } from "./hash.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = { rpc(fn: string, args: Record<string, unknown>): PromiseLike<RpcResult> };
export type LogFn = (event: Record<string, unknown>) => void;

export const HONEYPOT_FIELD = "website";
const SOURCE_KEY = /^[a-z0-9][a-z0-9-]{2,62}$/;
const MAX_BODY_BYTES = 16 * 1024;
const UTM_FIELDS = ["utm_source", "utm_medium", "utm_campaign", "utm_content", "utm_term"] as const;
const CLICK_FIELDS = ["gclid", "fbclid"] as const;
// Sinais do navegador para a Conversions API (cookies do Pixel e ids de clique extras).
const AD_SIGNAL_FIELDS = ["fbp", "fbc", "gbraid", "wbraid"] as const;

export type SourceConfig = {
  source_key: string;
  enabled: boolean;
  allowed_origins: string[];
  whatsapp_number: string | null;
  whatsapp_greeting: string | null;
};

export type SubmitResult = {
  accepted: boolean;
  code?: string;
  replay?: boolean;
  outcome?: string;
  first_touch?: string;
  lead_id?: string;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function text(value: unknown, max: number): string | null {
  if (typeof value !== "string" && typeof value !== "number") return null;
  // Caracteres de controle viram espaço (sem regex de controle, que o lint recusa).
  const cleaned = [...String(value)]
    .map((char) => (char.charCodeAt(0) < 32 || char.charCodeAt(0) === 127 ? " " : char))
    .join("")
    .trim();
  return cleaned ? cleaned.slice(0, max) : null;
}

export function sourceKeyOf(url: URL): string | null {
  const key = (url.searchParams.get("source") ?? "").trim().toLowerCase();
  return SOURCE_KEY.test(key) ? key : null;
}

export function normalizeOrigin(value: string | null | undefined): string | null {
  if (!value) return null;
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" && url.hostname !== "localhost") return null;
    return url.origin.toLowerCase();
  } catch {
    return null;
  }
}

export function originAllowed(origin: string | null, allowed: string[]): boolean {
  const normalized = normalizeOrigin(origin);
  if (!normalized) return false;
  return allowed.some((entry) => normalizeOrigin(entry) === normalized);
}

/**
 * IP para o limite por IP: só o cf-connecting-ip, que o Cloudflare sobrescreve.
 * O x-forwarded-for vem do cliente e furaria o limite; sem o cabeçalho da
 * borda não há IP confiável (null).
 */
export function clientIp(req: Request): string | null {
  return req.headers.get("cf-connecting-ip")?.trim() || null;
}

export { sha256Hex };

/** O IP nunca é gravado: só o hash, para o rate limit. */
export async function ipHash(req: Request): Promise<string | null> {
  const ip = clientIp(req);
  return ip ? sha256Hex(`eva-lead-intake:${ip}`) : null;
}

function readAttribution(source: Record<string, unknown>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const field of UTM_FIELDS) {
    const value = text(source[field], 200);
    if (value) out[field] = value;
  }
  for (const field of CLICK_FIELDS) {
    const value = text(source[field], 300);
    if (value) out[field] = value;
  }
  for (const field of AD_SIGNAL_FIELDS) {
    const value = text(source[field], 540);
    if (value) out[field] = value;
  }
  const page = text(source.page_url, 1000);
  if (page) out.page_url = page;
  const referrer = text(source.referrer, 1000);
  if (referrer) out.referrer = referrer;
  return out;
}

/** Campos aceitos do formulário do site/landing page. */
export function formPayload(body: Record<string, unknown>): Record<string, unknown> {
  const consentRaw = body.consent;
  const consent =
    consentRaw === true || consentRaw === "true" || consentRaw === "on" || consentRaw === "1";
  const submissionId = text(body.submission_id, 80);
  return {
    name: text(body.name, 120),
    phone: text(body.phone ?? body.whatsapp, 40),
    email: text(body.email, 254),
    product: text(body.product, 60),
    consent,
    consent_text: text(body.consent_text, 2000),
    consent_at: text(body.consent_at, 40),
    external_key: submissionId ? `form:${submissionId}` : null,
    ...readAttribution(body),
  };
}

/**
 * Sinais de anúncio do formulário: aceite próprio de anúncios (separado do aceite de contato),
 * cookies do Pixel e o event_id (= submission_id) que o Pixel usa, para deduplicar o Lead.
 */
export function adsSignalsPayload(body: Record<string, unknown>): Record<string, unknown> {
  const raw = body.ads_consent;
  const adsConsent = raw === true || raw === "true" || raw === "on" || raw === "1";
  return {
    ...readAttribution(body),
    ads_consent: adsConsent,
    ads_consent_version: adsConsent ? text(body.ads_consent_version, 40) : null,
    event_id: text(body.submission_id, 80),
  };
}

export function isHoneypotFilled(body: Record<string, unknown>): boolean {
  return text(body[HONEYPOT_FIELD], 200) !== null;
}

async function readBody(req: Request): Promise<Record<string, unknown> | null> {
  const raw = await req.text();
  if (new TextEncoder().encode(raw).length > MAX_BODY_BYTES) return null;
  const type = (req.headers.get("content-type") ?? "").toLowerCase();
  if (type.includes("application/x-www-form-urlencoded")) {
    return Object.fromEntries(new URLSearchParams(raw));
  }
  try {
    const parsed = JSON.parse(raw);
    return isRecord(parsed) ? parsed : null;
  } catch {
    return null;
  }
}

export function statusForCode(code: string | undefined): number {
  switch (code) {
    case "source_unknown":
      return 404;
    case "intake_disabled":
      return 503;
    case "rate_limited":
      return 429;
    case "invalid_phone":
    case "invalid_name":
    case "invalid_email":
    case "consent_required":
      return 422;
    default:
      return 500;
  }
}

function corsHeaders(origin: string | null, allowed: boolean): Record<string, string> {
  const headers: Record<string, string> = { Vary: "Origin" };
  if (allowed && origin) {
    headers["Access-Control-Allow-Origin"] = origin;
    headers["Access-Control-Allow-Methods"] = "POST, OPTIONS";
    headers["Access-Control-Allow-Headers"] = "content-type";
    headers["Access-Control-Max-Age"] = "600";
  }
  return headers;
}

function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...headers },
  });
}

export function whatsappUrl(number: string, message: string): string {
  return `https://wa.me/${number}?text=${encodeURIComponent(message)}`;
}

async function loadSource(client: RpcClient, sourceKey: string): Promise<SourceConfig | null> {
  const { data, error } = await client.rpc("eva_lead_intake_source_config", {
    p_source_key: sourceKey,
  });
  if (error) throw new Error(error.message ?? "source_config_failed");
  if (!isRecord(data)) return null;
  return {
    source_key: String(data.source_key ?? sourceKey),
    enabled: data.enabled === true,
    allowed_origins: Array.isArray(data.allowed_origins)
      ? data.allowed_origins.filter((item): item is string => typeof item === "string")
      : [],
    whatsapp_number: typeof data.whatsapp_number === "string" ? data.whatsapp_number : null,
    whatsapp_greeting: typeof data.whatsapp_greeting === "string" ? data.whatsapp_greeting : null,
  };
}

export type LeadIntakeDeps = {
  client: () => RpcClient | null;
  log: LogFn;
};

/**
 * POST /lead-intake?source=<fonte>  formulário (JSON ou form-urlencoded).
 * GET  /lead-intake?source=<fonte>&wa=1&utm_...  link de WhatsApp: grava o código de
 *      origem e redireciona para wa.me com a mensagem pronta.
 */
export function createLeadIntakeHandler(deps: LeadIntakeDeps) {
  return async (req: Request): Promise<Response> => {
    const url = new URL(req.url);
    const sourceKey = sourceKeyOf(url);
    const origin = req.headers.get("Origin");
    const client = deps.client();
    if (!client) return json(503, { ok: false, error: "unavailable" });
    if (!sourceKey) return json(404, { ok: false, error: "source_unknown" });

    let source: SourceConfig | null;
    try {
      source = await loadSource(client, sourceKey);
    } catch (error) {
      deps.log({ event: "lead_intake_source_failed", source: sourceKey, reason: String(error) });
      return json(503, { ok: false, error: "unavailable" });
    }
    if (!source) return json(404, { ok: false, error: "source_unknown" });

    if (req.method === "GET" && url.searchParams.get("wa") === "1") {
      return whatsappRedirect(req, url, client, source, deps.log);
    }

    const allowed = originAllowed(origin, source.allowed_origins);
    const cors = corsHeaders(origin, allowed);
    if (req.method === "OPTIONS") {
      return new Response(null, { status: allowed ? 204 : 403, headers: cors });
    }
    if (req.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" }, cors);
    if (!allowed) return json(403, { ok: false, error: "origin_not_allowed" }, cors);
    if (!source.enabled) return json(503, { ok: false, error: "intake_disabled" }, cors);

    const body = await readBody(req);
    if (!body) return json(400, { ok: false, error: "invalid_body" }, cors);
    // Robô preencheu o campo escondido: resposta igual à de sucesso, nada é gravado.
    if (isHoneypotFilled(body)) {
      deps.log({ event: "lead_intake_honeypot", source: sourceKey });
      return json(200, { ok: true }, cors);
    }

    const { data, error } = await client.rpc("eva_lead_intake_submit", {
      p_source_key: sourceKey,
      p_capture_kind: "form",
      p_payload: formPayload(body),
      p_ip_hash: await ipHash(req),
    });
    if (error || !isRecord(data)) {
      deps.log({ event: "lead_intake_submit_failed", source: sourceKey, code: error?.code });
      return json(500, { ok: false, error: "unavailable" }, cors);
    }
    const result = data as SubmitResult;
    deps.log({
      event: "lead_intake_submit",
      source: sourceKey,
      accepted: result.accepted,
      code: result.code ?? null,
      outcome: result.outcome ?? null,
      first_touch: result.first_touch ?? null,
      replay: result.replay ?? false,
    });
    if (!result.accepted) {
      return json(
        statusForCode(result.code),
        { ok: false, error: result.code ?? "rejected" },
        cors,
      );
    }
    // Sinais de anúncio (fbp/fbc, aceite de anúncios, event_id do Pixel): melhor esforço, nunca
    // derruba o lead nem muda a resposta ao navegador.
    if (typeof result.lead_id === "string") {
      try {
        const { error: signalsError } = await client.rpc("eva_lead_intake_ads_signals", {
          p_source_key: sourceKey,
          p_lead_id: result.lead_id,
          p_payload: adsSignalsPayload(body),
        });
        if (signalsError) deps.log({ event: "lead_intake_ads_signals_failed", source: sourceKey });
      } catch {
        deps.log({ event: "lead_intake_ads_signals_failed", source: sourceKey });
      }
    }
    return json(200, { ok: true }, cors);
  };
}

async function whatsappRedirect(
  req: Request,
  url: URL,
  client: RpcClient,
  source: SourceConfig,
  log: LogFn,
): Promise<Response> {
  const params = Object.fromEntries(url.searchParams);
  const fallbackNumber = source.whatsapp_number;
  const fallbackText = source.whatsapp_greeting ?? "Olá!";
  let number = fallbackNumber;
  let message = fallbackText;
  try {
    const { data, error } = await client.rpc("eva_lead_intake_whatsapp_ref_create", {
      p_source_key: source.source_key,
      p_payload: {
        ...readAttribution(params),
        page_url: text(params.page_url, 1000) ?? text(req.headers.get("referer"), 1000),
      },
      p_ip_hash: await ipHash(req),
    });
    if (!error && isRecord(data)) {
      if (typeof data.whatsapp_number === "string") number = data.whatsapp_number;
      if (typeof data.text === "string") message = data.text;
      log({
        event: "lead_intake_whatsapp_ref",
        source: source.source_key,
        code: data.code ?? null,
      });
    } else if (error) {
      log({ event: "lead_intake_whatsapp_ref_failed", source: source.source_key });
    }
  } catch {
    log({ event: "lead_intake_whatsapp_ref_failed", source: source.source_key });
  }
  // Sem número cadastrado a fonte não tem link de WhatsApp.
  if (!number) return json(404, { ok: false, error: "whatsapp_not_configured" });
  return new Response(null, {
    status: 302,
    headers: { Location: whatsappUrl(number, message), "Cache-Control": "no-store" },
  });
}

// ── Meta Lead Ads ──────────────────────────────────────────────────────────────────────

/** X-Hub-Signature-256: "sha256=" + HMAC-SHA256(corpo bruto, app secret) em hex. */
export async function verifyMetaSignature(
  rawBody: string,
  header: string | null,
  appSecret: string,
): Promise<boolean> {
  if (!header || !appSecret) return false;
  const match = /^sha256=([0-9a-f]{64})$/i.exec(header.trim());
  if (!match) return false;
  const expected = await hmacSha256Hex(appSecret, rawBody);
  return timingSafeEqualText(expected, match[1].toLowerCase());
}

export type MetaLeadgenChange = {
  leadgen_id: string;
  page_id: string | null;
  form_id: string | null;
  ad_id: string | null;
  adgroup_id: string | null;
  created_time: number | null;
};

export function leadgenChanges(payload: unknown): MetaLeadgenChange[] {
  if (!isRecord(payload) || !Array.isArray(payload.entry)) return [];
  const out: MetaLeadgenChange[] = [];
  for (const entry of payload.entry) {
    if (!isRecord(entry) || !Array.isArray(entry.changes)) continue;
    for (const change of entry.changes) {
      if (!isRecord(change) || change.field !== "leadgen" || !isRecord(change.value)) continue;
      const value = change.value;
      const leadgenId = text(value.leadgen_id, 64);
      if (!leadgenId) continue;
      out.push({
        leadgen_id: leadgenId,
        page_id: text(value.page_id ?? entry.id, 64),
        form_id: text(value.form_id, 64),
        ad_id: text(value.ad_id, 64),
        adgroup_id: text(value.adgroup_id, 64),
        created_time: typeof value.created_time === "number" ? value.created_time : null,
      });
    }
  }
  return out;
}

export type MetaLeadDetails = {
  created_time?: string;
  field_data?: Array<{ name?: string; values?: unknown[] }>;
  ad_id?: string;
  adset_id?: string;
  campaign_id?: string;
  form_id?: string;
  custom_disclaimer_responses?: Array<{ checkbox_key?: string; is_checked?: string | boolean }>;
};

const META_NAME_FIELDS = ["full_name", "nome_completo", "nome", "name"];
const META_PHONE_FIELDS = ["phone_number", "telefone", "whatsapp", "celular", "phone"];
const META_EMAIL_FIELDS = ["email", "e-mail", "work_email"];

function fieldMap(details: MetaLeadDetails): Map<string, string> {
  const map = new Map<string, string>();
  for (const field of details.field_data ?? []) {
    const key = (field.name ?? "").toLowerCase().trim();
    const value = Array.isArray(field.values) ? text(field.values[0], 254) : null;
    if (key && value && !map.has(key)) map.set(key, value);
  }
  return map;
}

function firstOf(map: Map<string, string>, keys: string[]): string | null {
  for (const key of keys) {
    const value = map.get(key);
    if (value) return value;
  }
  return null;
}

/** Campos do formulário nativo do Meta para o mesmo lead do site. */
export function metaLeadPayload(
  change: MetaLeadgenChange,
  details: MetaLeadDetails,
): Record<string, unknown> {
  const fields = fieldMap(details);
  const name =
    firstOf(fields, META_NAME_FIELDS) ??
    ([fields.get("first_name"), fields.get("last_name")].filter(Boolean).join(" ") || null);
  const disclaimers = details.custom_disclaimer_responses ?? [];
  const declined = disclaimers.some(
    (item) => item.is_checked === false || item.is_checked === "false" || item.is_checked === "0",
  );
  const formId = details.form_id ?? change.form_id;
  const createdAt =
    details.created_time ??
    (change.created_time ? new Date(change.created_time * 1000).toISOString() : null);
  return {
    name,
    phone: firstOf(fields, META_PHONE_FIELDS),
    email: firstOf(fields, META_EMAIL_FIELDS),
    consent: !declined,
    consent_text: `Formulário de cadastro do Meta Lead Ads (formulário ${formId ?? "?"}), enviado pelo próprio usuário com a política de privacidade da MobiMedical.`,
    consent_at: createdAt,
    external_key: `meta:${change.leadgen_id}`,
    utm_source: "facebook",
    utm_medium: "paid_social",
    utm_campaign: text(details.campaign_id, 200),
    utm_content: text(details.ad_id ?? change.ad_id, 200),
    meta_page_id: change.page_id,
    meta_form_id: formId,
    meta_leadgen_id: change.leadgen_id,
    meta_ad_id: details.ad_id ?? change.ad_id,
    meta_adset_id: details.adset_id ?? change.adgroup_id,
    meta_campaign_id: details.campaign_id ?? null,
  };
}

export type MetaLeadsDeps = {
  client: () => RpcClient | null;
  verifyToken: string | null;
  appSecret: string | null;
  fetchLead: (leadgenId: string) => Promise<MetaLeadDetails | null>;
  log: LogFn;
};

export function createMetaLeadsHandler(deps: MetaLeadsDeps) {
  return async (req: Request): Promise<Response> => {
    const url = new URL(req.url);
    if (req.method === "GET") {
      const mode = url.searchParams.get("hub.mode");
      const token = url.searchParams.get("hub.verify_token") ?? "";
      const challenge = url.searchParams.get("hub.challenge") ?? "";
      if (
        mode === "subscribe" &&
        deps.verifyToken &&
        timingSafeEqualText(token, deps.verifyToken) &&
        /^[0-9A-Za-z_-]{1,128}$/.test(challenge)
      ) {
        return new Response(challenge, { status: 200, headers: { "Content-Type": "text/plain" } });
      }
      return json(403, { ok: false, error: "verification_failed" });
    }
    if (req.method !== "POST") return json(405, { ok: false, error: "method_not_allowed" });
    if (!deps.appSecret) return json(503, { ok: false, error: "not_configured" });

    const raw = await req.text();
    if (new TextEncoder().encode(raw).length > 256 * 1024) {
      return json(413, { ok: false, error: "too_large" });
    }
    if (!(await verifyMetaSignature(raw, req.headers.get("x-hub-signature-256"), deps.appSecret))) {
      deps.log({ event: "meta_leads_signature_invalid" });
      return json(401, { ok: false, error: "invalid_signature" });
    }
    let payload: unknown;
    try {
      payload = JSON.parse(raw);
    } catch {
      return json(400, { ok: false, error: "invalid_body" });
    }
    const client = deps.client();
    if (!client) return json(503, { ok: false, error: "unavailable" });

    let transientFailure = false;
    for (const change of leadgenChanges(payload)) {
      try {
        const { data: sourceData, error: sourceError } = await client.rpc(
          "eva_lead_intake_meta_source",
          { p_page_id: change.page_id },
        );
        if (sourceError) throw new Error("meta_source_failed");
        if (!isRecord(sourceData) || sourceData.enabled !== true) {
          deps.log({
            event: "meta_leads_skipped",
            reason: "source_disabled",
            page: change.page_id,
          });
          continue;
        }
        const details = await deps.fetchLead(change.leadgen_id);
        if (!details) throw new Error("meta_lead_fetch_failed");
        const { data, error } = await client.rpc("eva_lead_intake_submit", {
          p_source_key: sourceData.source_key,
          p_capture_kind: "meta_lead_ads",
          p_payload: metaLeadPayload(change, details),
          p_ip_hash: null,
        });
        if (error || !isRecord(data)) throw new Error("meta_lead_submit_failed");
        const result = data as SubmitResult;
        deps.log({
          event: "meta_leads_submit",
          source: sourceData.source_key,
          accepted: result.accepted,
          code: result.code ?? null,
          outcome: result.outcome ?? null,
          first_touch: result.first_touch ?? null,
          replay: result.replay ?? false,
        });
      } catch (error) {
        transientFailure = true;
        deps.log({
          event: "meta_leads_failed",
          reason: String((error as Error)?.message ?? error),
        });
      }
    }
    // Falha temporária: o Meta reenvia; a entrada é idempotente pelo leadgen_id.
    return transientFailure ? json(500, { ok: false, error: "retry" }) : json(200, { ok: true });
  };
}
