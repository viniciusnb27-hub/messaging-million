import { sha256Hex } from "../_shared/hash.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { z } from "https://esm.sh/zod@4.4.3";
import {
  pickInboundLeadMatch,
  type InboundLeadCandidate,
} from "../_shared/crm-inbound-lead-match.ts";
import {
  ADS_CONSENT_VERSION,
  adsAttributionCall,
  leadConversionEventId,
} from "../_shared/crm-inbound-lead-ads.ts";
import {
  issuePortalHandoff,
  portalHandoffRequest,
  type PortalHandoffRpc,
} from "../_shared/crm-inbound-lead-portal-handoff.ts";
import { canonicalBrazilianWhatsAppPhone } from "../_shared/phone.ts";

const MAX_BODY_BYTES = 262_144;
const MAX_CLOCK_SKEW_MS = 5 * 60 * 1000;

class ApiError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

const inputSchema = z
  .object({
    external_id: z.string().trim().min(1).max(160).optional(),
    name: z.string().trim().min(1).max(200).optional(),
    phone: z.string().trim().min(6).max(40).optional(),
    email: z.string().trim().email().max(320).optional(),
    source: z.string().trim().min(2).max(100).default("api"),
    pipeline_id: z.string().uuid().optional(),
    stage_id: z.string().uuid().optional(),
    assigned_seller_id: z.string().uuid().optional(),
    tags: z.array(z.string().trim().min(1).max(80)).max(25).default([]),
    preferences: z
      .object({
        whatsapp: z.enum(["unknown", "opted_in", "opted_out"]).optional(),
        email: z.enum(["unknown", "opted_in", "opted_out"]).optional(),
      })
      .default({}),
    legal_basis: z.enum(["consent", "legitimate_interest", "contract", "other"]).optional(),
    metadata: z.record(z.string(), z.unknown()).default({}),
    // Sinais de anúncio e aceite LGPD para anúncios (opcional; payload antigo continua igual).
    // Id de clique fora do formato é descartado em adsAttributionCall; o aceite é estrito.
    ads: z
      .object({
        fbclid: z.string().max(500).optional(),
        fbc: z.string().max(540).optional(),
        fbp: z.string().max(80).optional(),
        gclid: z.string().max(500).optional(),
        gbraid: z.string().max(500).optional(),
        wbraid: z.string().max(500).optional(),
        landing_url: z.string().trim().url().max(1000).optional(),
        consent: z
          .object({
            granted: z.boolean(),
            version: z.string().trim().regex(ADS_CONSENT_VERSION),
          })
          .strict()
          .optional(),
      })
      .strict()
      .optional(),
    // Passagem de uso único para o cadastro do portal (20261031150000). Sem o campo, a resposta
    // é a de sempre.
    portal_handoff: z.boolean().optional(),
  })
  .superRefine((value, ctx) => {
    if (!value.phone && !value.email) {
      ctx.addIssue({ code: "custom", message: "phone_or_email_required" });
    }
  });

type Input = z.infer<typeof inputSchema>;

// A trava do arquivamento da MobiMedical (55000, crm_lead_archived_*) recusa qualquer escrita em
// lead arquivado. É uma recusa de regra, não falha do servidor: vira 409 claro, nunca 500.
function archivedLeadApiError(error: unknown): ApiError | null {
  const detail = error as { code?: unknown; message?: unknown } | null;
  if (
    detail?.code === "55000" &&
    typeof detail.message === "string" &&
    detail.message.startsWith("crm_lead_archived_")
  ) {
    return new ApiError(
      409,
      "lead_archived",
      "Este contato foi arquivado e não recebe novas entradas.",
    );
  }
  return null;
}

function response(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    },
  });
}

// Telefone canônico do Brasil (55 + DDD + 9 dígitos) quando der; senão só os dígitos.
// A mesma regra do banco (private.eva_phone_br_canonical), para o lead não duplicar e o
// descadastro achar o número independentemente de como ele chegou.
function normalizePhone(value?: string): string | null {
  if (!value) return null;
  const digits = value.replace(/\D/g, "");
  if (digits.length < 8) return null;
  return canonicalBrazilianWhatsAppPhone(value) ?? digits;
}

// Formas já gravadas em crm_lead_identities: só dígitos digitados e canônica.
function phoneLookupValues(value?: string): string[] {
  if (!value) return [];
  const digits = value.replace(/\D/g, "");
  const canonical = normalizePhone(value);
  return [...new Set([digits, canonical].filter((entry): entry is string => !!entry))];
}

function normalizeEmail(value?: string): string | null {
  return value ? value.trim().toLowerCase() : null;
}

function constantTimeEqual(left: Uint8Array, right: Uint8Array): boolean {
  if (left.byteLength !== right.byteLength) return false;
  let mismatch = 0;
  for (let i = 0; i < left.byteLength; i += 1) mismatch |= left[i] ^ right[i];
  return mismatch === 0;
}

async function hmac(secret: string, value: string): Promise<Uint8Array> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(value)));
}

function signatureBytes(value: string): Uint8Array | null {
  const normalized = value.trim().replace(/^sha256=/i, "");
  if (!/^[0-9a-f]{64}$/i.test(normalized)) return null;
  const output = new Uint8Array(normalized.length / 2);
  for (let i = 0; i < output.length; i += 1)
    output[i] = Number.parseInt(normalized.slice(i * 2, i * 2 + 2), 16);
  return output;
}

function cleanMetadata(value: Record<string, unknown>): Record<string, unknown> {
  const safe: Record<string, unknown> = {};
  for (const [key, entry] of Object.entries(value)) {
    if (/password|secret|token|authorization|cookie/i.test(key)) continue;
    safe[key.slice(0, 80)] = entry;
  }
  return safe;
}

// Resposta com a passagem para o portal, só quando o site pediu e o lead pode recebê-la. Sem o
// pedido (ou com qualquer recusa) devolve o mesmo objeto, sem tocar em nada.
async function withPortalHandoff(
  db: ReturnType<typeof createClient>,
  empresaId: string,
  input: Input,
  body: unknown,
): Promise<unknown> {
  const request = portalHandoffRequest({
    portal_handoff: input.portal_handoff,
    name: input.name,
    canonicalPhone: normalizePhone(input.phone),
    metadata: input.metadata,
  });
  const leadId = (body as { lead_id?: unknown } | null)?.lead_id;
  if (!request || typeof leadId !== "string" || !z.string().uuid().safeParse(leadId).success)
    return body;
  const rpc: PortalHandoffRpc = (fn, args) => db.rpc(fn, args);
  const handoff = await issuePortalHandoff(rpc, empresaId, leadId, request);
  return handoff ? { ...(body as Record<string, unknown>), portal_handoff: handoff } : body;
}

async function resolvePipeline(
  db: ReturnType<typeof createClient>,
  empresaId: string,
  input: Input,
): Promise<{ pipelineId: string; stageId: string }> {
  let pipelineId = input.pipeline_id;
  if (pipelineId) {
    const { data, error } = await db
      .from("pipelines")
      .select("id")
      .eq("id", pipelineId)
      .eq("empresa_id", empresaId)
      .is("archived_at", null)
      .maybeSingle();
    if (error) throw error;
    if (!data) throw new ApiError(422, "invalid_pipeline", "Pipeline não pertence à empresa.");
  } else {
    const { data, error } = await db
      .from("pipelines")
      .select("id")
      .eq("empresa_id", empresaId)
      .is("archived_at", null)
      .order("position")
      .limit(1)
      .maybeSingle();
    if (error) throw error;
    if (!data) throw new ApiError(409, "pipeline_required", "Empresa sem pipeline configurado.");
    pipelineId = (data as { id: string }).id;
  }

  let stageId = input.stage_id;
  if (stageId) {
    const { data, error } = await db
      .from("pipeline_stages")
      .select("id")
      .eq("id", stageId)
      .eq("pipeline_id", pipelineId!)
      .eq("empresa_id", empresaId)
      .maybeSingle();
    if (error) throw error;
    if (!data)
      throw new ApiError(422, "invalid_stage", "Etapa não pertence ao pipeline da empresa.");
  } else {
    const { data, error } = await db
      .from("pipeline_stages")
      .select("id")
      .eq("pipeline_id", pipelineId!)
      .eq("empresa_id", empresaId)
      .order("position")
      .limit(1)
      .maybeSingle();
    if (error) throw error;
    if (!data) throw new ApiError(409, "stage_required", "Pipeline sem etapa configurada.");
    stageId = (data as { id: string }).id;
  }
  if (!pipelineId || !stageId) throw new ApiError(409, "pipeline_required", "Pipeline incompleto.");
  return { pipelineId, stageId };
}

async function resolveDefaultInboundQueue(
  db: ReturnType<typeof createClient>,
  empresaId: string,
): Promise<string | null> {
  const { data, error } = await db
    .from("crm_lead_intake_queues")
    .select("id")
    .eq("empresa_id", empresaId)
    .eq("is_default_inbound", true)
    .eq("active", true)
    .maybeSingle();
  if (error) throw error;
  return (data as { id: string } | null)?.id ?? null;
}

async function resolveLead(
  db: ReturnType<typeof createClient>,
  empresaId: string,
  phones: string[],
  email: string | null,
): Promise<{ leadId: string | null; archivedLeadIds: string[] }> {
  const leadIds = new Set<string>();
  const lookups: Array<[string[], string[]]> = [
    [["phone", "phone_br"], phones],
    [["email"], email ? [email] : []],
  ];
  for (const [kinds, values] of lookups) {
    if (values.length === 0) continue;
    const { data, error } = await db
      .from("crm_lead_identities")
      .select("lead_id")
      .eq("empresa_id", empresaId)
      .in("kind", kinds)
      .in("canonical_value", values)
      .limit(5);
    if (error) throw error;
    for (const row of (data ?? []) as Array<{ lead_id: string }>) leadIds.add(row.lead_id);
  }
  if (leadIds.size === 0) return { leadId: null, archivedLeadIds: [] };
  // Lead arquivado não recebe a entrada: a trava do arquivamento recusa a escrita (55000).
  const { data: leads, error: leadsError } = await db
    .from("crm_leads")
    .select("id,lifecycle_status")
    .eq("empresa_id", empresaId)
    .in("id", [...leadIds]);
  if (leadsError) throw leadsError;
  const match = pickInboundLeadMatch((leads ?? []) as InboundLeadCandidate[]);
  if (match.kind === "conflict") {
    throw new ApiError(
      409,
      "identity_conflict",
      "As identidades informadas pertencem a leads distintos.",
    );
  }
  return {
    leadId: match.kind === "matched" ? match.leadId : null,
    archivedLeadIds: match.archivedLeadIds,
  };
}

async function bindIdentity(
  db: ReturnType<typeof createClient>,
  empresaId: string,
  leadId: string,
  kind: "phone" | "phone_br" | "email",
  canonicalValue: string | null,
  displayValue: string | undefined,
): Promise<void> {
  if (!canonicalValue) return;
  const { error } = await db.from("crm_lead_identities").upsert(
    {
      empresa_id: empresaId,
      lead_id: leadId,
      kind,
      canonical_value: canonicalValue,
      display_value: displayValue ?? canonicalValue,
      last_seen_at: new Date().toISOString(),
    },
    { onConflict: "empresa_id,kind,canonical_value" },
  );
  if (error) throw error;
}

Deno.serve(async (request) => {
  let inboundRequestId: string | null = null;
  let db: ReturnType<typeof createClient> | null = null;
  try {
    if (request.method === "OPTIONS")
      return new Response(null, { status: 204, headers: { Allow: "POST, OPTIONS" } });
    if (request.method !== "POST")
      throw new ApiError(405, "method_not_allowed", "Método não permitido.");

    const contentLength = Number(request.headers.get("content-length") ?? 0);
    if (contentLength > MAX_BODY_BYTES)
      throw new ApiError(413, "payload_too_large", "Payload excede o limite permitido.");
    const raw = await request.text();
    if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES)
      throw new ApiError(413, "payload_too_large", "Payload excede o limite permitido.");

    const empresaId = request.headers.get("x-eva-empresa-id")?.trim();
    const keyId = request.headers.get("x-eva-key-id")?.trim();
    const timestamp = request.headers.get("x-eva-timestamp")?.trim();
    const suppliedSignature = signatureBytes(request.headers.get("x-eva-signature") ?? "");
    const idempotencyKey = request.headers.get("idempotency-key")?.trim();
    if (!empresaId || !keyId || !timestamp || !suppliedSignature || !idempotencyKey) {
      throw new ApiError(
        401,
        "missing_authentication",
        "Cabeçalhos de autenticação obrigatórios ausentes.",
      );
    }
    if (
      !z.string().uuid().safeParse(empresaId).success ||
      keyId.length > 80 ||
      idempotencyKey.length > 160
    ) {
      throw new ApiError(400, "invalid_authentication", "Cabeçalhos de autenticação inválidos.");
    }
    const receivedAt = Number(timestamp);
    if (!Number.isFinite(receivedAt) || Math.abs(Date.now() - receivedAt) > MAX_CLOCK_SKEW_MS) {
      throw new ApiError(401, "stale_signature", "Assinatura expirada.");
    }

    let inputUnknown: unknown;
    try {
      inputUnknown = raw ? JSON.parse(raw) : {};
    } catch {
      throw new ApiError(400, "invalid_json", "JSON inválido.");
    }
    const parsed = inputSchema.safeParse(inputUnknown);
    if (!parsed.success) throw new ApiError(400, "invalid_payload", "Payload inválido.");
    const input = parsed.data;

    const serviceUrl = Deno.env.get("SUPABASE_URL");
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    if (!serviceUrl || !serviceKey)
      throw new ApiError(500, "missing_configuration", "Integração indisponível.");
    db = createClient(serviceUrl, serviceKey);

    const { data: keyRows, error: keyError } = await db.rpc("get_crm_inbound_api_key", {
      p_empresa_id: empresaId,
      p_key_id: keyId,
    });
    if (keyError) throw keyError;
    const key = (Array.isArray(keyRows) ? keyRows[0] : keyRows) as {
      secret: string;
      active: boolean;
      expires_at: string | null;
    } | null;
    if (!key?.active || (key.expires_at && new Date(key.expires_at).getTime() <= Date.now())) {
      throw new ApiError(401, "invalid_signature", "Assinatura inválida.");
    }
    const expectedSignature = await hmac(String(key.secret), `${timestamp}.${raw}`);
    if (!constantTimeEqual(expectedSignature, suppliedSignature)) {
      throw new ApiError(401, "invalid_signature", "Assinatura inválida.");
    }

    const hash = await sha256Hex(raw);
    let reclaimedRequestId: string | null = null;
    const { data: inserted, error: insertRequestError } = await db
      .from("crm_lead_inbound_requests")
      .insert({
        empresa_id: empresaId,
        key_id: keyId,
        idempotency_key: idempotencyKey,
        request_hash: hash,
      })
      .select("id")
      .maybeSingle();
    if (insertRequestError) {
      const { data: previous, error: previousError } = await db
        .from("crm_lead_inbound_requests")
        .select("id,request_hash,status,response_body,error_code")
        .eq("empresa_id", empresaId)
        .eq("idempotency_key", idempotencyKey)
        .maybeSingle();
      if (previousError || !previous) throw insertRequestError;
      if (previous.request_hash !== hash)
        throw new ApiError(
          409,
          "idempotency_conflict",
          "Chave de idempotência reutilizada com outro payload.",
        );
      // A resposta gravada nunca tem o token; a repetição do mesmo pedido com portal_handoff
      // recebe uma passagem nova (a anterior do lead é revogada pelo banco).
      if (previous.status === "completed" && previous.response_body)
        return response(200, await withPortalHandoff(db, empresaId, input, previous.response_body));
      if (previous.status !== "failed")
        throw new ApiError(409, "request_in_progress", "Solicitação em processamento.");
      // Uma tentativa que falhou pode ser refeita com a mesma chave e o mesmo payload: o
      // cliente não fica preso a um erro 500 de um descadastro que nunca foi gravado.
      const { data: reclaimed, error: reclaimError } = await db
        .from("crm_lead_inbound_requests")
        .update({ status: "received", error_code: null, completed_at: null })
        .eq("id", String(previous.id))
        .eq("status", "failed")
        .select("id")
        .maybeSingle();
      if (reclaimError) throw reclaimError;
      if (!reclaimed)
        throw new ApiError(409, "request_in_progress", "Solicitação em processamento.");
      reclaimedRequestId = (reclaimed as { id: string }).id;
    }
    inboundRequestId = reclaimedRequestId ?? (inserted as { id: string } | null)?.id ?? null;
    if (!inboundRequestId)
      throw new ApiError(
        500,
        "request_tracking_failed",
        "Não foi possível registrar a solicitação.",
      );

    const phone = normalizePhone(input.phone);
    const email = normalizeEmail(input.email);
    const { leadId, archivedLeadIds } = await resolveLead(
      db,
      empresaId,
      phoneLookupValues(input.phone),
      email,
    );
    const now = new Date().toISOString();
    let resolvedLeadId = leadId;
    let wasCreated = false;
    // Telefone/e-mail só de lead arquivado: lead novo e ativo, o arquivado não é tocado.
    const overArchived = !leadId && archivedLeadIds.length > 0;

    if (!resolvedLeadId) {
      const { pipelineId, stageId } = await resolvePipeline(db, empresaId, input);
      // Vendedor informado mantém o contrato da integração. Sem ele, o lead espera na fila
      // de entrada configurada da empresa até um vendedor elegível pegar.
      const defaultInboundQueueId = input.assigned_seller_id
        ? null
        : await resolveDefaultInboundQueue(db, empresaId);
      if (input.assigned_seller_id) {
        const { data: seller, error: sellerError } = await db
          .from("crm_empresa_members")
          .select("user_id")
          .eq("empresa_id", empresaId)
          .eq("user_id", input.assigned_seller_id)
          .eq("active", true)
          .maybeSingle();
        if (sellerError) throw sellerError;
        if (!seller) throw new ApiError(422, "invalid_seller", "Vendedor não pertence à empresa.");
      }
      const { data: lastLead, error: lastLeadError } = await db
        .from("crm_leads")
        .select("position")
        .eq("pipeline_id", pipelineId)
        .eq("stage_id", stageId)
        .order("position", { ascending: false })
        .limit(1)
        .maybeSingle();
      if (lastLeadError) throw lastLeadError;
      const { data: created, error: createError } = await db
        .from("crm_leads")
        .insert({
          empresa_id: empresaId,
          pipeline_id: pipelineId,
          stage_id: stageId,
          contact_name: input.name ?? email ?? phone ?? "Lead sem nome",
          // Sobre lead arquivado, telefone e e-mail entram depois das identidades: o gatilho
          // private.sync_crm_lead_identities faria "on conflict do update" na identidade que
          // ainda aponta para o arquivado, e a trava do arquivamento recusaria (55000).
          contact_number: overArchived ? null : (phone ?? input.phone ?? null),
          primary_email: overArchived ? null : email,
          assigned_seller_id: input.assigned_seller_id ?? null,
          lead_queue_id: defaultInboundQueueId,
          position: Number((lastLead as { position?: number } | null)?.position ?? -1) + 1,
        })
        .select("id")
        .single();
      if (createError) throw createError;
      resolvedLeadId = (created as { id: string }).id;
      wasCreated = true;
    } else {
      const update: Record<string, unknown> = { updated_at: now };
      if (input.name) update.contact_name = input.name;
      if (input.phone) update.contact_number = phone ?? input.phone;
      if (email) update.primary_email = email;
      const { error: updateError } = await db
        .from("crm_leads")
        .update(update)
        .eq("id", resolvedLeadId)
        .eq("empresa_id", empresaId);
      if (updateError) throw updateError;
    }

    if (!resolvedLeadId)
      throw new ApiError(500, "lead_resolution_failed", "Não foi possível resolver o lead.");
    await bindIdentity(db, empresaId, resolvedLeadId, "phone", phone, input.phone);
    if (phone && canonicalBrazilianWhatsAppPhone(phone) === phone)
      await bindIdentity(db, empresaId, resolvedLeadId, "phone_br", phone, input.phone);
    await bindIdentity(db, empresaId, resolvedLeadId, "email", email, input.email);
    if (overArchived) {
      // As identidades acima já passaram para o lead novo (a trava confere só o lead de
      // destino, como na mesclagem da Diretoria); agora os gatilhos de telefone, phone_br e
      // consentimento acham a identidade no próprio lead.
      const { error: contactError } = await db
        .from("crm_leads")
        .update({ contact_number: phone ?? input.phone ?? null, primary_email: email })
        .eq("id", resolvedLeadId)
        .eq("empresa_id", empresaId);
      if (contactError) throw contactError;
    }

    if (wasCreated) {
      // Marco "Lead entrou" (contrato da captação, sem dado pessoal): a fila da Conversions API
      // (private.eva_ads_conversion_on_ledger, flag eva.ads_conversions) nasce daqui com o event_id
      // lead:lead:<lead_id>, o mesmo que o Pixel do site usa.
      const { error: ledgerError } = await db.from("eva_event_ledger").insert({
        empresa_id: empresaId,
        aggregate_type: "client",
        aggregate_id: resolvedLeadId,
        event_type: "lead.created",
        payload: {
          empresa_id: empresaId,
          client_id: resolvedLeadId,
          lead_id: resolvedLeadId,
          actor: "INBOUND_API",
          source: input.source,
        },
      });
      if (ledgerError) throw ledgerError;
    }

    const originExternalId = input.external_id ?? `request:${idempotencyKey}`;
    const { error: originError } = await db.from("crm_lead_origins").upsert(
      {
        empresa_id: empresaId,
        lead_id: resolvedLeadId,
        source: input.source,
        external_id: originExternalId,
        attribution: {
          ...cleanMetadata(input.metadata),
          ...(input.ads?.landing_url ? { landing_url: input.ads.landing_url } : {}),
        },
        last_seen_at: now,
      },
      { onConflict: "empresa_id,source,external_id" },
    );
    if (originError) throw originError;

    for (const tagName of [...new Set(input.tags.map((tag) => tag.trim()))]) {
      const { data: tag, error: tagError } = await db
        .from("crm_lead_tags")
        .upsert({ empresa_id: empresaId, name: tagName }, { onConflict: "empresa_id,name" })
        .select("id")
        .single();
      if (tagError) throw tagError;
      const { error: linkError } = await db
        .from("crm_lead_tag_links")
        .upsert(
          { empresa_id: empresaId, lead_id: resolvedLeadId, tag_id: tag.id },
          { onConflict: "lead_id,tag_id" },
        );
      if (linkError) throw linkError;
    }

    for (const channel of ["whatsapp", "email"] as const) {
      const preference = input.preferences[channel];
      if (!preference) continue;
      const { error: preferenceError } = await db.from("crm_contact_preferences").upsert(
        {
          empresa_id: empresaId,
          lead_id: resolvedLeadId,
          channel,
          preference,
          legal_basis: input.legal_basis ?? null,
          source: input.source,
          updated_at: now,
        },
        { onConflict: "empresa_id,lead_id,channel" },
      );
      if (preferenceError) throw preferenceError;
      if (preference === "opted_out") {
        // O índice único da supressão é por expressão (produto); o upsert do PostgREST não
        // consegue apontá-lo (42P10). A gravação vai por RPC (insert ... where not exists).
        const { error: suppressionError } = await db.rpc("eva_crm_record_api_optout", {
          p_empresa_id: empresaId,
          p_lead_id: resolvedLeadId,
          p_channel: channel,
          p_reason: "descadastro recebido pela API",
          p_source: input.source,
        });
        if (suppressionError) throw suppressionError;
      }
    }

    // Aceite LGPD para anúncios: só com consent no payload. granted:false revoga e cancela os
    // envios pendentes do lead; sem consent, nada muda.
    const ads = adsAttributionCall(input.ads, input.metadata);
    if (ads) {
      const { error: adsError } = await db.rpc("eva_ads_lead_attribution_record", {
        p_empresa_id: empresaId,
        p_lead_id: resolvedLeadId,
        p_signals: ads.signals,
        p_consent: ads.consent,
        p_source: "SITE_API",
      });
      if (adsError) throw adsError;
    }

    const result = {
      lead_id: resolvedLeadId,
      created: wasCreated,
      status: "accepted",
      lead_event_id: leadConversionEventId(resolvedLeadId),
    };
    const { error: auditError } = await db.from("crm_lead_audit_events").insert({
      empresa_id: empresaId,
      lead_id: resolvedLeadId,
      source: "inbound_api",
      action: wasCreated ? "lead_created" : "lead_matched",
      metadata: {
        key_id: keyId,
        source: input.source,
        external_id: input.external_id ?? null,
        ...(archivedLeadIds.length > 0 ? { archived_lead_ids: archivedLeadIds } : {}),
      },
    });
    if (auditError) throw auditError;
    const { error: doneError } = await db
      .from("crm_lead_inbound_requests")
      .update({
        status: "completed",
        lead_id: resolvedLeadId,
        response_body: result,
        completed_at: now,
      })
      .eq("id", inboundRequestId);
    if (doneError) throw doneError;
    // Depois de o pedido ficar completed: response_body gravado acima é sempre o resultado sem token.
    return response(wasCreated ? 201 : 200, await withPortalHandoff(db, empresaId, input, result));
  } catch (caught) {
    const error: unknown = archivedLeadApiError(caught) ?? caught;
    // Erro interno (banco, rede) nunca pode sumir sem rastro: só tipo e código, sem payload.
    if (!(error instanceof ApiError)) {
      const detail = error as { code?: unknown; name?: unknown } | null;
      console.error(
        JSON.stringify({
          event: "crm_inbound_lead_internal_error",
          error_type: typeof detail?.name === "string" ? detail.name : typeof error,
          error_code: typeof detail?.code === "string" ? detail.code : null,
        }),
      );
    }
    if (inboundRequestId && db) {
      const { error: trackError } = await db
        .from("crm_lead_inbound_requests")
        .update({
          status: "failed",
          error_code: error instanceof ApiError ? error.code : "internal_error",
          completed_at: new Date().toISOString(),
        })
        .eq("id", inboundRequestId);
      if (trackError) {
        // Sem isso a solicitação ficaria "received" e a repetição receberia 409 para sempre.
        console.error(JSON.stringify({ event: "crm_inbound_lead_status_not_saved" }));
      }
    }
    const apiError =
      error instanceof ApiError
        ? error
        : new ApiError(500, "internal_error", "Não foi possível receber o lead.");
    return response(apiError.status, { error: { code: apiError.code, message: apiError.message } });
  }
});
