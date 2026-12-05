import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { createChannelsHandler, type RpcClient } from "./core.ts";
import {
  type OdCredentials,
  type OdPartner,
  odWebhookShapeOk,
  OpenDeliveryAdapter,
} from "./adapters/opendelivery.ts";
import type { ChannelAdapter } from "./ports.ts";

// Canais externos do MobiPedidos (verify_jwt = false). Desligada até
// EVA_PEDIDOS_CHANNELS_ENABLED=true. iFood continua sem adaptador (adapters/ifood.ts).
// Parceiros Open Delivery vêm de pedidos_private.channel_od_partners (flag od_channels_enabled
// e enabled por linha); a lista vazia mantém tudo desligado. A service role só chama RPCs
// mobipedidos_channel_* e mobipedidos_od_*.
let cached: RpcClient | null = null;

function serviceClient(): RpcClient | null {
  if (cached) return cached;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  cached = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    db: { schema: "pedidos" },
  }) as unknown as RpcClient;
  return cached;
}

const adapters = new Map<string, ChannelAdapter>();
const odCodes = new Set<string>();

// A lista de parceiros muda raramente: no máximo uma leitura a cada 30 s por isolate.
const REFRESH_TTL_MS = 30_000;
let refreshedAt = 0;

async function refreshAdapters(client: RpcClient): Promise<void> {
  if (Date.now() - refreshedAt < REFRESH_TTL_MS) return;
  const { data, error } = await client.rpc("mobipedidos_od_partner_list", {});
  if (error) throw new Error("MP-CHANNEL-500-RPC");
  const partners = (Array.isArray(data) ? data : []) as OdPartner[];
  const wanted = new Set(partners.map((p) => p.channel_code));
  for (const code of odCodes) {
    if (!wanted.has(code)) {
      adapters.delete(code);
      odCodes.delete(code);
    }
  }
  refreshedAt = Date.now();
  for (const partner of partners) {
    odCodes.add(partner.channel_code);
    adapters.set(
      partner.channel_code,
      new OpenDeliveryAdapter({
        partner,
        fetchFn: fetch,
        credentials: async (merchantId): Promise<OdCredentials> => {
          const result = await client.rpc("mobipedidos_od_credentials", {
            p_channel_code: partner.channel_code,
            p_external_merchant_id: merchantId,
          });
          if (result.error || !result.data) throw new Error("MP-CHANNEL-401-CREDENTIALS");
          return result.data as OdCredentials;
        },
      }),
    );
  }
}

Deno.serve(
  createChannelsHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_CHANNELS_ENABLED") === "true",
    client: serviceClient,
    adapters,
    refreshAdapters,
    webhookPrecheck: (_channel, headers) => odWebhookShapeOk(headers),
    cronSecret: Deno.env.get("PEDIDOS_CHANNELS_CRON_SECRET"),
    log: (event) => console.error(JSON.stringify(event)),
  }),
);
