import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  HttpError,
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";
import { hasActiveCampaignMembership } from "../_shared/optout.ts";
import {
  EmailProviderError,
  plainTextFromHtml,
  renderEmailTemplate,
  retryDelaySeconds,
  sendResendEmail,
  sha256Hex,
} from "../_shared/email-delivery.ts";
import {
  checkContactFrequency,
  contactFrequencyRetryMs,
  recordProactiveContact,
} from "../_shared/contactFrequency.ts";

// Envios simultâneos por rodada; o 429 do Resend segue retryable via markFailure.
const DELIVERY_CONCURRENCY = 5;
const CLAIM_BATCH_SIZE = 20;

type Outbox = {
  id: string;
  user_id: string;
  campaign_id: string | null;
  recipient_id: string | null;
  category: "marketing" | "transactional" | "test" | "report";
  recipient_email: string;
  subject: string | null;
  html_content: string | null;
  text_content: string | null;
  idempotency_key: string;
  unsubscribe_token_hash: string | null;
  attempt_count: number;
  claim_token: string | null;
  created_at: string;
};

type Campaign = {
  id: string;
  empresa_id: string;
  status: string;
  approval_status: string;
  category: "marketing" | "transactional";
  topic: string;
  from_name: string;
  from_email: string;
  reply_to: string | null;
  subject_template: string;
  html_template: string;
  text_template: string | null;
};

type Recipient = {
  id: string;
  lead_id: string | null;
  cnpj_digits: string | null;
  destination_hash: string | null;
  email: string;
  name: string | null;
  phone: string | null;
  custom_vars: Record<string, string> | null;
};

type DispatchAuthorization = {
  allowed: boolean;
  reason?: string;
};

function outboundEnabled(request: Request): boolean {
  return request.headers.get("x-eva-email-outbound-enabled") === "true";
}

function runtimeConfig() {
  const apiKey = Deno.env.get("RESEND_API_KEY")?.trim();
  const appUrl = Deno.env.get("EVA_PUBLIC_APP_URL")?.trim();
  const supabaseUrl = Deno.env.get("SUPABASE_URL")?.trim();
  if (!apiKey)
    throw new HttpError(
      503,
      "email_provider_unconfigured",
      "O provedor de e-mail não está configurado.",
    );
  if (!appUrl || !/^https:\/\//i.test(appUrl)) {
    throw new HttpError(
      503,
      "email_public_url_unconfigured",
      "A URL pública do app não está configurada.",
    );
  }
  if (!supabaseUrl || !/^https:\/\//i.test(supabaseUrl)) {
    throw new HttpError(
      503,
      "email_functions_url_unconfigured",
      "A URL das Functions não está configurada.",
    );
  }
  return {
    apiKey,
    appUrl: appUrl.replace(/\/+$/, ""),
    functionsUrl: `${supabaseUrl.replace(/\/+$/, "")}/functions/v1`,
  };
}

function formatSender(name: string, email: string): string {
  const safeName =
    name
      .replace(/[\r\n<>]/g, " ")
      .replace(/\s+/g, " ")
      .trim() || "EVA";
  return `${safeName} <${email}>`;
}

function randomUnsubscribeToken(): string {
  return `${crypto.randomUUID().replace(/-/g, "")}${crypto.randomUUID().replace(/-/g, "")}`;
}

function isRetryable(error: EmailProviderError): boolean {
  return error.outcome === "retryable";
}

async function loadCampaign(service: ReturnType<typeof createServiceClient>, campaignId: string) {
  const { data, error } = await service
    .from("email_campaigns")
    .select(
      "id, empresa_id, status, approval_status, category, topic, from_name, from_email, reply_to, subject_template, html_template, text_template",
    )
    .eq("id", campaignId)
    .maybeSingle();
  if (error) throw error;
  return data as Campaign | null;
}

async function loadRecipient(service: ReturnType<typeof createServiceClient>, recipientId: string) {
  const { data, error } = await service
    .from("email_campaign_recipients")
    .select("id, lead_id, cnpj_digits, destination_hash, email, name, phone, custom_vars")
    .eq("id", recipientId)
    .maybeSingle();
  if (error) throw error;
  return data as Recipient | null;
}

async function markRecipient(
  service: ReturnType<typeof createServiceClient>,
  recipientId: string | null,
  status: string,
) {
  if (!recipientId) return;
  await service.from("email_campaign_recipients").update({ status }).eq("id", recipientId);
}

async function markSuppressed(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  workerId: string,
  reason: string,
) {
  await service
    .from("email_delivery_outbox")
    .update({
      status: "suppressed",
      claimed_at: null,
      claim_token: null,
      next_attempt_at: null,
      provider_category: "suppressed",
      provider_code: "recipient_suppressed",
      last_error: reason,
    })
    .eq("id", outbox.id)
    .eq("status", "sending")
    .eq("claim_token", workerId);
  await markRecipient(service, outbox.recipient_id, "suppressed");
}

async function hasActiveConsent(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  campaign: Campaign | null,
): Promise<boolean> {
  if (outbox.category !== "marketing") return true;
  if (!campaign) throw new HttpError(409, "email_campaign_missing", "Campaign is unavailable.");
  const [
    { data: suppression, error: suppressionError },
    { data: subscription, error: subscriptionError },
  ] = await Promise.all([
    service
      .from("email_suppressions")
      .select("id")
      .eq("empresa_id", campaign.empresa_id)
      .eq("email", outbox.recipient_email)
      .maybeSingle(),
    service
      .from("email_subscriptions")
      .select("status, consented_at")
      .eq("empresa_id", campaign.empresa_id)
      .eq("email", outbox.recipient_email)
      .eq("topic", campaign.topic)
      .maybeSingle(),
  ]);
  if (suppressionError) throw suppressionError;
  if (subscriptionError) throw subscriptionError;
  return (
    !suppression && subscription?.status === "subscribed" && Boolean(subscription.consented_at)
  );
}

async function isCrmSuppressed(
  service: ReturnType<typeof createServiceClient>,
  campaign: Campaign | null,
  recipient: Recipient | null,
): Promise<boolean> {
  if (!campaign || !recipient) return false;
  const { data: identity, error: identityError } = await service
    .from("crm_lead_identities")
    .select("lead_id")
    .eq("empresa_id", campaign.empresa_id)
    .eq("kind", "email")
    .eq("canonical_value", recipient.email)
    .maybeSingle();
  if (identityError) throw identityError;
  const leadIds = [recipient.lead_id, identity?.lead_id].filter((value): value is string =>
    Boolean(value),
  );
  const destinationHash =
    recipient.destination_hash ?? (await sha256Hex(recipient.email.trim().toLowerCase()));
  const [leadSuppression, externalSuppression] = await Promise.all([
    leadIds.length > 0
      ? service
          .from("crm_contact_suppressions")
          .select("id")
          .eq("empresa_id", campaign.empresa_id)
          .eq("active", true)
          .in("channel", ["all", "email"])
          .in("lead_id", leadIds)
          .limit(1)
      : Promise.resolve({ data: [], error: null }),
    service
      .from("crm_contact_suppressions")
      .select("id")
      .eq("empresa_id", campaign.empresa_id)
      .eq("active", true)
      .in("channel", ["all", "email"])
      .or(
        [
          recipient.cnpj_digits && /^\d{14}$/.test(recipient.cnpj_digits)
            ? `cnpj_digits.eq.${recipient.cnpj_digits}`
            : null,
          `destination_hash.eq.${destinationHash}`,
        ]
          .filter(Boolean)
          .join(","),
      )
      .limit(1),
  ]);
  if (leadSuppression.error) throw leadSuppression.error;
  if (externalSuppression.error) throw externalSuppression.error;
  return (leadSuppression.data ?? []).length > 0 || (externalSuppression.data ?? []).length > 0;
}

async function persistPreparedContent(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  workerId: string,
  campaign: Campaign | null,
  recipient: Recipient | null,
  appUrl: string,
  functionsUrl: string,
) {
  if (outbox.subject && outbox.html_content && outbox.text_content) {
    return {
      subject: outbox.subject,
      html: outbox.html_content,
      text: outbox.text_content,
      unsubscribeUrl: null as string | null,
      oneClickUnsubscribeUrl: null as string | null,
    };
  }
  if (!campaign) throw new HttpError(409, "email_content_missing", "Email content is unavailable.");
  if (!recipient)
    throw new HttpError(409, "email_recipient_missing", "O destinatário não está disponível.");

  const rawToken = outbox.category === "marketing" ? randomUnsubscribeToken() : null;
  const unsubscribeUrl = rawToken
    ? `${appUrl}/email-preferences?token=${encodeURIComponent(rawToken)}`
    : null;
  const oneClickUnsubscribeUrl = rawToken
    ? `${functionsUrl}/email-unsubscribe?token=${encodeURIComponent(rawToken)}`
    : null;
  const templateRecipient = {
    email: recipient.email,
    name: recipient.name,
    phone: recipient.phone,
    customVars: recipient.custom_vars,
  };
  const subject = renderEmailTemplate(
    campaign.subject_template,
    templateRecipient,
    unsubscribeUrl ?? undefined,
  );
  const html = renderEmailTemplate(
    campaign.html_template,
    templateRecipient,
    unsubscribeUrl ?? undefined,
  );
  const text = renderEmailTemplate(
    campaign.text_template || plainTextFromHtml(campaign.html_template),
    templateRecipient,
    unsubscribeUrl ?? undefined,
  );
  const tokenHash = rawToken ? await sha256Hex(rawToken) : null;
  const { error } = await service
    .from("email_delivery_outbox")
    .update({
      subject,
      html_content: html,
      text_content: text,
      unsubscribe_token_hash: tokenHash,
    })
    .eq("id", outbox.id)
    .eq("status", "sending")
    .eq("claim_token", workerId);
  if (error) throw error;
  return { subject, html, text, unsubscribeUrl, oneClickUnsubscribeUrl };
}

async function markAccepted(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  workerId: string,
  providerMessageId: string,
) {
  const now = new Date().toISOString();
  const { error } = await service
    .from("email_delivery_outbox")
    .update({
      status: "accepted",
      claimed_at: null,
      claim_token: null,
      next_attempt_at: null,
      provider_message_id: providerMessageId,
      provider_category: "accepted",
      provider_code: null,
      last_error: null,
      accepted_at: now,
    })
    .eq("id", outbox.id)
    .eq("status", "sending")
    .eq("claim_token", workerId);
  if (error) throw error;
  await markRecipient(service, outbox.recipient_id, "accepted");
  await service.from("email_delivery_events").upsert(
    {
      outbox_id: outbox.id,
      provider_event_id: `email.sent:${providerMessageId}`,
      event_type: "email.sent",
      occurred_at: now,
      detail: { provider_message_id: providerMessageId },
    },
    { onConflict: "provider_event_id", ignoreDuplicates: true },
  );
}

async function markFailure(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  workerId: string,
  error: unknown,
) {
  const providerError =
    error instanceof EmailProviderError
      ? error
      : new EmailProviderError(null, "unknown", "retryable", "email_delivery_failed");
  const stillInsideIdempotencyWindow =
    Date.now() - new Date(outbox.created_at).getTime() < 23 * 60 * 60 * 1000;
  const retry = isRetryable(providerError) && stillInsideIdempotencyWindow;
  const status = retry
    ? "pending"
    : providerError.outcome === "retryable"
      ? "delivery_unknown"
      : "failed";
  const nextAttemptAt = retry
    ? new Date(Date.now() + retryDelaySeconds(outbox.attempt_count) * 1000).toISOString()
    : null;
  await service
    .from("email_delivery_outbox")
    .update({
      status,
      claimed_at: null,
      claim_token: null,
      next_attempt_at: nextAttemptAt,
      provider_category: providerError.category,
      provider_code: providerError.code,
      last_error:
        status === "delivery_unknown"
          ? "O provedor não confirmou se o e-mail foi aceito. Revise antes de reenviar."
          : status === "failed"
            ? "O provedor rejeitou o e-mail."
            : "O envio será repetido usando a mesma chave de idempotência.",
    })
    .eq("id", outbox.id)
    .eq("status", "sending")
    .eq("claim_token", workerId);
  await markRecipient(service, outbox.recipient_id, status);

  if (providerError.category === "authentication" && outbox.campaign_id) {
    await service
      .from("email_campaigns")
      .update({ status: "paused", error_message: "Credencial do provedor de e-mail rejeitada." })
      .eq("id", outbox.campaign_id)
      .eq("status", "running");
  }
}

async function releaseDispatchClaim(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  workerId: string,
) {
  const { error } = await service
    .from("email_delivery_outbox")
    .update({ status: "pending", claimed_at: null, claim_token: null, last_error: null })
    .eq("id", outbox.id)
    .eq("status", "sending")
    .eq("claim_token", workerId);
  if (error) throw error;
}

async function authorizeCampaignDispatch(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  workerId: string,
): Promise<DispatchAuthorization | null> {
  if (!outbox.campaign_id) return { allowed: true };
  const { data, error } = await service.rpc("eva_campaign_dispatch_authorize", {
    p_campaign_kind: "email",
    p_campaign_id: outbox.campaign_id,
    p_delivery_id: outbox.id,
    p_claim_token: workerId,
  });
  if (error) return null;
  return data as DispatchAuthorization;
}

async function refreshCampaign(
  service: ReturnType<typeof createServiceClient>,
  campaignId: string,
) {
  // Contagem por status no banco: ler as linhas truncaria em 1000 (limite do PostgREST).
  const countByStatus = async (statuses: string[]) => {
    const { count, error } = await service
      .from("email_delivery_outbox")
      .select("id", { count: "exact", head: true })
      .eq("campaign_id", campaignId)
      .in("status", statuses);
    if (error) throw error;
    return count ?? 0;
  };
  const unknownCount = await countByStatus(["delivery_unknown"]);
  if (unknownCount > 0) {
    await service
      .from("email_campaigns")
      .update({
        status: "paused",
        error_message: "Há e-mails sem confirmação que exigem revisão antes de novo envio.",
      })
      .eq("id", campaignId)
      .eq("status", "running");
    return;
  }
  const openCount = await countByStatus(["pending", "sending"]);
  if (openCount === 0) {
    await service
      .from("email_campaigns")
      .update({ status: "completed", completed_at: new Date().toISOString(), error_message: null })
      .eq("id", campaignId)
      .eq("status", "running");
  }
}

async function processOutbox(
  service: ReturnType<typeof createServiceClient>,
  outbox: Outbox,
  config: ReturnType<typeof runtimeConfig>,
) {
  const workerId = outbox.claim_token;
  if (!workerId) return { outbox_id: outbox.id, outcome: "claim_lost" };
  const campaign = outbox.campaign_id ? await loadCampaign(service, outbox.campaign_id) : null;
  if (
    campaign &&
    !(await hasActiveCampaignMembership(service, campaign.empresa_id, outbox.user_id))
  ) {
    await service
      .from("email_campaigns")
      .update({
        status: "paused",
        error_message: "Associação da empresa revogada; envio bloqueado.",
      })
      .eq("id", campaign.id)
      .eq("status", "running");
    await releaseDispatchClaim(service, outbox, workerId);
    return { outbox_id: outbox.id, outcome: "membership_revoked" };
  }
  if (
    outbox.campaign_id &&
    outbox.category !== "report" &&
    (!campaign || campaign.status !== "running")
  ) {
    await service
      .from("email_delivery_outbox")
      .update({ status: "pending", claimed_at: null, claim_token: null })
      .eq("id", outbox.id)
      .eq("status", "sending")
      .eq("claim_token", workerId);
    return { outbox_id: outbox.id, outcome: "campaign_not_running" };
  }
  if (!campaign && outbox.category !== "report")
    throw new HttpError(409, "email_campaign_missing", "Campaign is unavailable.");
  const recipient = outbox.recipient_id ? await loadRecipient(service, outbox.recipient_id) : null;
  if (
    (await isCrmSuppressed(service, campaign, recipient)) ||
    !(await hasActiveConsent(service, outbox, campaign))
  ) {
    await markSuppressed(
      service,
      outbox,
      workerId,
      "Destinatário sem consentimento ativo ou suprimido.",
    );
    return { outbox_id: outbox.id, outcome: "suppressed" };
  }
  // Teto de contato proativo por pessoa somando canais (flag eva.teto_contato_canais). Só
  // e-mail de campanha de marketing conta; transacional, teste e relatório ficam de fora.
  const frequencyRpc = (fn: string, args: Record<string, unknown>) => service.rpc(fn, args);
  const frequency =
    campaign && outbox.category === "marketing"
      ? await checkContactFrequency(frequencyRpc, {
          empresaId: campaign.empresa_id,
          channel: "email",
          destination: outbox.recipient_email,
        })
      : null;
  if (frequency && !frequency.allowed) {
    const { error: deferError } = await service
      .from("email_delivery_outbox")
      .update({
        status: "pending",
        claimed_at: null,
        claim_token: null,
        last_error: null,
        next_attempt_at: new Date(Date.now() + contactFrequencyRetryMs(frequency)).toISOString(),
      })
      .eq("id", outbox.id)
      .eq("status", "sending")
      .eq("claim_token", workerId);
    if (deferError) throw deferError;
    logEvent("email_delivery_contact_frequency_deferred", {
      message: "E-mail adiado: a pessoa já atingiu o teto de contatos proativos.",
      code: "email_contact_frequency_limited",
      outbox_id: outbox.id,
      campaign_id: outbox.campaign_id,
      reason: frequency.reason,
    });
    return { outbox_id: outbox.id, outcome: "contact_frequency_limited" };
  }
  const prepared = await persistPreparedContent(
    service,
    outbox,
    workerId,
    campaign,
    recipient,
    config.appUrl,
    config.functionsUrl,
  );
  // This is the last server-side decision before the provider transport. Test
  // outbox rows intentionally use the same boundary as normal campaign rows.
  const dispatchAuthorization = await authorizeCampaignDispatch(service, outbox, workerId);
  if (!dispatchAuthorization?.allowed) {
    await releaseDispatchClaim(service, outbox, workerId);
    return {
      outbox_id: outbox.id,
      outcome: dispatchAuthorization
        ? "dispatch_not_authorized"
        : "dispatch_authorization_unavailable",
    };
  }
  const response = await sendResendEmail({
    apiKey: config.apiKey,
    from: campaign
      ? formatSender(campaign.from_name, campaign.from_email)
      : "EVA <comunicacao@mail.yattatecnologia.com>",
    replyTo: campaign?.reply_to,
    to: outbox.recipient_email,
    subject: prepared.subject,
    html: prepared.html,
    text: prepared.text,
    idempotencyKey: outbox.idempotency_key,
    unsubscribeUrl: prepared.unsubscribeUrl,
    oneClickUnsubscribeUrl: prepared.oneClickUnsubscribeUrl,
    tags: [
      { name: "outbox_id", value: outbox.id },
      ...(outbox.campaign_id ? [{ name: "campaign_id", value: outbox.campaign_id }] : []),
    ],
  });
  await markAccepted(service, outbox, workerId, response.providerMessageId ?? "");
  if (
    campaign &&
    frequency &&
    !(await recordProactiveContact(frequencyRpc, {
      empresaId: campaign.empresa_id,
      channel: "email",
      destination: outbox.recipient_email,
      source: "email_campaign",
      wouldBlock: frequency.wouldBlock,
    }))
  ) {
    logEvent("email_delivery_contact_frequency_record_failed", {
      message: "E-mail aceito, mas não consegui registrar o contato no teto por pessoa.",
      code: "email_contact_frequency_record_failed",
      outbox_id: outbox.id,
    });
  }
  return { outbox_id: outbox.id, outcome: "accepted" };
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireInternalRequest(request);
    if (!outboundEnabled(request)) {
      return jsonResponse(request, 423, {
        error: { code: "email_outbound_disabled", message: "O envio de e-mails está desativado." },
      });
    }
    const config = runtimeConfig();
    const service = createServiceClient();
    const workerId = crypto.randomUUID();
    const { data, error } = await service.rpc("claim_email_delivery_outbox", {
      p_limit: CLAIM_BATCH_SIZE,
      p_worker_id: workerId,
    });
    if (error) throw error;

    const items = (data ?? []) as Outbox[];
    const outcomes: { outbox_id: string; outcome: string }[] = new Array(items.length);
    const campaignIds = new Set<string>();
    for (const outbox of items) if (outbox.campaign_id) campaignIds.add(outbox.campaign_id);
    let cursor = 0;
    // Lanes puxam do mesmo cursor: no máximo DELIVERY_CONCURRENCY envios em voo.
    const lane = async () => {
      while (cursor < items.length) {
        const index = cursor++;
        const outbox = items[index];
        try {
          outcomes[index] = await processOutbox(service, outbox, config);
        } catch (error) {
          await markFailure(service, outbox, workerId, error);
          outcomes[index] = { outbox_id: outbox.id, outcome: "failed" };
          logEvent("email_delivery_attempt_failed", {
            outbox_id: outbox.id,
            campaign_id: outbox.campaign_id,
            error_type: error instanceof Error ? error.name : typeof error,
          });
        }
      }
    };
    await Promise.all(
      Array.from({ length: Math.min(DELIVERY_CONCURRENCY, items.length) }, () => lane()),
    );
    for (const campaignId of campaignIds) await refreshCampaign(service, campaignId);
    return jsonResponse(request, 200, { processed: outcomes.length, outcomes });
  } catch (error) {
    logEvent("email_delivery_worker_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
