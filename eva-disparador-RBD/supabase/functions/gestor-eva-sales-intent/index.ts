import { gestorServe } from "../_shared/gestor/serve.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import { verifyHmac } from "../_shared/gestor/hmac.ts";
import { persistInbox } from "../_shared/gestor/inbox.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";

gestorServe(async (request) => {
  const id = requestId(request);
  if (request.method === "OPTIONS") return jsonResponse({}, 204);
  if (request.method !== "POST") return jsonResponse({ error: "Method not allowed" }, 405);

  try {
    const secret = Deno.env.get("GESTOR_EVA_WEBHOOK_SECRET");
    if (!secret) throw new Error("EVA webhook secret is missing.");

    const body = new Uint8Array(await request.arrayBuffer());
    await verifyHmac({
      secret,
      body,
      signature: request.headers.get("x-eva-signature"),
    });

    const payload = JSON.parse(new TextDecoder().decode(body)) as {
      externalEventId: string;
      externalLeadId: string;
      externalSellerId: string;
      externalCampaignId?: string;
      organizationId: string;
      customer: { name: string; phone?: string; email?: string };
      interestedProducts: string[];
      metadata?: Record<string, unknown>;
    };

    if (!payload.externalEventId || !payload.organizationId || !payload.customer?.name) {
      return jsonResponse({ error: "Invalid sales intent." }, 422);
    }

    const client = serviceClient();
    const persisted = await persistInbox(client, {
      organizationId: payload.organizationId,
      provider: "EVA",
      eventId: payload.externalEventId,
      eventType: "sales.intent.received.v1",
      aggregateExternalId: payload.externalLeadId,
      payload,
      headers: {
        "x-request-id": id,
      },
    });

    return jsonResponse(
      {
        accepted: true,
        duplicate: persisted.duplicate,
        inboxId: persisted.id ?? null,
        requestId: id,
      },
      persisted.duplicate ? 200 : 202,
    );
  } catch (error) {
    return errorResponse(error, id, 401);
  }
});
