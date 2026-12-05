import { createFileRoute } from "@tanstack/react-router";
import type {} from "@tanstack/react-start";
import {
  MeiAudienceError,
  importMeiAudience,
  meiAudienceStatus,
  parseMeiAudienceRequest,
  syncOfferedOnSend,
} from "@/lib/eva/lead-vault/campaign-audience";

const headers = { "cache-control": "no-store, max-age=0" };
const MAX_BODY_BYTES = 4_000;

/**
 * Público de MEI da Base de Leads para uma campanha em rascunho. POST, mesma origem, só
 * Diretoria (a RPC confere com o token de quem chama). Desligado até LEAD_DATA_SOURCE_MODE,
 * LEAD_DATA_NODE_READ_ONLY_ENABLED e LEAD_DATA_CAMPAIGN_AUDIENCE_ENABLED estarem ligados.
 * Telefone nunca volta para o navegador: a resposta traz só contagens.
 */
export const Route = createFileRoute("/api/lead-data/v1/campaign-audience")({
  server: {
    handlers: {
      POST: async ({ request }) => {
        if (!request.headers.get("authorization")?.startsWith("Bearer "))
          return Response.json({ error: "unauthorized" }, { status: 401, headers });
        let body: unknown;
        try {
          const raw = await request.text();
          if (new TextEncoder().encode(raw).byteLength > MAX_BODY_BYTES)
            return Response.json({ error: "payload_too_large" }, { status: 413, headers });
          body = JSON.parse(raw);
        } catch {
          return Response.json({ error: "invalid_json" }, { status: 400, headers });
        }
        if ((body as { action?: unknown } | null)?.action === "status")
          return Response.json(meiAudienceStatus(), { headers });
        if ((body as { action?: unknown } | null)?.action === "offered_sync") {
          try {
            const campaignId = String((body as { campaignId?: unknown }).campaignId ?? "");
            return Response.json(await syncOfferedOnSend(request, campaignId), { headers });
          } catch (error) {
            if (error instanceof MeiAudienceError)
              return Response.json({ error: error.code }, { status: error.status, headers });
            return Response.json({ error: "offered_sync_failed" }, { status: 500, headers });
          }
        }
        const input = parseMeiAudienceRequest(body);
        if (!input) return Response.json({ error: "invalid_request" }, { status: 400, headers });
        try {
          return Response.json(await importMeiAudience(request, input), { headers });
        } catch (error) {
          if (error instanceof MeiAudienceError)
            return Response.json({ error: error.code }, { status: error.status, headers });
          return Response.json({ error: "campaign_audience_failed" }, { status: 500, headers });
        }
      },
    },
  },
});
