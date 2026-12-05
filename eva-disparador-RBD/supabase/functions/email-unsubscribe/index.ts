import { createServiceClient, logEvent } from "../_shared/request-security.ts";
import { sha256Hex } from "../_shared/email-delivery.ts";

function publicAppUrl(): string | null {
  const value = Deno.env.get("EVA_PUBLIC_APP_URL")?.trim().replace(/\/+$/, "");
  return value && /^https:\/\//i.test(value) ? value : null;
}

function redirectToPreferencePage(request: Request, status: string) {
  const appUrl = publicAppUrl();
  if (!appUrl)
    return new Response(JSON.stringify({ status }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  return Response.redirect(`${appUrl}/email-preferences?status=${encodeURIComponent(status)}`, 302);
}

function redirectToConfirmationPage(token: string) {
  const appUrl = publicAppUrl();
  if (!appUrl)
    return new Response(JSON.stringify({ token }), {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  return Response.redirect(`${appUrl}/email-preferences?token=${encodeURIComponent(token)}`, 302);
}

async function readToken(request: Request): Promise<string | null> {
  const fromQuery = new URL(request.url).searchParams.get("token")?.trim();
  if (fromQuery) return fromQuery;
  if (request.method !== "POST") return null;
  const body = await request.text();
  const contentType = request.headers.get("content-type") ?? "";
  if (contentType.includes("application/json")) {
    const parsed = JSON.parse(body || "{}") as { token?: unknown };
    return typeof parsed.token === "string" ? parsed.token.trim() : null;
  }
  return new URLSearchParams(body).get("token")?.trim() ?? null;
}

Deno.serve(async (request) => {
  if (!new Set(["GET", "POST"]).has(request.method)) {
    return new Response("Method not allowed", { status: 405, headers: { Allow: "GET, POST" } });
  }

  try {
    const token = await readToken(request);
    if (!token || !/^[0-9a-f]{64}$/i.test(token)) {
      return request.method === "POST"
        ? new Response(null, { status: 400 })
        : redirectToPreferencePage(request, "invalid");
    }
    if (request.method === "GET") {
      return redirectToConfirmationPage(token);
    }
    const service = createServiceClient();
    const tokenHash = await sha256Hex(token);
    const { data: outbox, error } = await service
      .from("email_delivery_outbox")
      .select("id, user_id, empresa_id, recipient_email, recipient_id, campaign_id, category")
      .eq("unsubscribe_token_hash", tokenHash)
      .eq("category", "marketing")
      .maybeSingle();
    if (error) throw error;
    if (!outbox) {
      return request.method === "POST"
        ? new Response(null, { status: 404 })
        : redirectToPreferencePage(request, "invalid");
    }

    const { data: campaign, error: campaignError } = await service
      .from("email_campaigns")
      .select("topic")
      .eq("id", outbox.campaign_id)
      .maybeSingle();
    if (campaignError) throw campaignError;
    const topic = campaign?.topic || "marketing";
    const now = new Date().toISOString();

    const { error: subscriptionError } = await service.from("email_subscriptions").upsert(
      {
        empresa_id: outbox.empresa_id,
        user_id: outbox.user_id,
        email: outbox.recipient_email,
        topic,
        status: "unsubscribed",
        consent_source: null,
        consented_at: null,
        unsubscribed_at: now,
      },
      { onConflict: "empresa_id,email,topic" },
    );
    if (subscriptionError) throw subscriptionError;
    const { error: suppressionError } = await service.from("email_suppressions").upsert(
      {
        empresa_id: outbox.empresa_id,
        user_id: outbox.user_id,
        email: outbox.recipient_email,
        reason: "unsubscribe",
      },
      { onConflict: "empresa_id,email", ignoreDuplicates: true },
    );
    if (suppressionError) throw suppressionError;
    // O descadastro também vale no CRM: sem isso o lead continuava elegível para as outras
    // campanhas e para o motor de follow-up. Se a gravação falhar, responde erro para o
    // provedor/navegador tentar de novo.
    let leadId: string | null = null;
    if (outbox.recipient_id) {
      const { data: recipient, error: recipientError } = await service
        .from("email_campaign_recipients")
        .select("lead_id")
        .eq("id", outbox.recipient_id)
        .maybeSingle();
      if (recipientError) throw recipientError;
      leadId = (recipient as { lead_id?: string | null } | null)?.lead_id ?? null;
    }
    const { error: crmError } = await service.rpc("eva_email_unsubscribe_to_crm", {
      p_empresa_id: outbox.empresa_id,
      p_lead_id: leadId,
      p_email: outbox.recipient_email,
      p_source: "email_unsubscribe",
    });
    if (crmError) throw crmError;
    await service
      .from("email_campaign_recipients")
      .update({ status: "suppressed" })
      .eq("id", outbox.recipient_id ?? "00000000-0000-0000-0000-000000000000");

    logEvent("email_recipient_unsubscribed", { outbox_id: outbox.id, topic });
    return request.method === "POST"
      ? new Response(null, { status: 204 })
      : redirectToPreferencePage(request, "unsubscribed");
  } catch (error) {
    logEvent("email_unsubscribe_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return request.method === "POST"
      ? new Response(null, { status: 503 })
      : redirectToPreferencePage(request, "error");
  }
});
