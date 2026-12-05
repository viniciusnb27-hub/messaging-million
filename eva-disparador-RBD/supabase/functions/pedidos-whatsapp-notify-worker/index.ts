import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import {
  createServiceClient,
  getDeviceCredentials,
  requireInternalOrServiceRoleRequest,
} from "../_shared/request-security.ts";
import { createNotifyWorker, type RpcClient } from "./core.ts";

// Worker dos avisos de pedido (verify_jwt = false; credencial de serviço dentro).
// Desligado até EVA_PEDIDOS_WHATSAPP_ENABLED=true. Ver README.md para a cadência.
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

Deno.serve(
  createNotifyWorker({
    enabled: Deno.env.get("EVA_PEDIDOS_WHATSAPP_ENABLED") === "true",
    authorize: async (req) => {
      try {
        await requireInternalOrServiceRoleRequest(req);
        return true;
      } catch {
        return false;
      }
    },
    service: serviceClient,
    send: async ({ deviceId, number, text, idempotencyKey }) => {
      const admin = createServiceClient();
      const { data: device } = await admin
        .from("devices")
        .select("id, provider, instance_name")
        .eq("id", deviceId)
        .single();
      if (!device) throw Object.assign(new Error("device"), { code: "device_not_found" });
      const credentials = await getDeviceCredentials(admin, deviceId);
      // As barreiras de envio da EVA (efeito externo, destino, faixa transacional) continuam valendo.
      await deliverTextMessage(
        {
          service: admin,
          device: { ...device, ...credentials },
          source: "followup",
          idempotencyKey,
          persistMessage: false,
          auditContent: "[aviso de pedido MobiPedidos]",
          // "sistema" é aviso interno e recusaria todo consumidor; "flow_crm" tem janela de 8h-20h e
          // 2 por contato/dia. Aviso de pedido usa a faixa própria do MobiPedidos.
          transactional: { reason: "pedido_mobipedidos", origin: "sistema" },
        },
        number,
        text,
      );
    },
    log: (event) => console.error(JSON.stringify(event)),
  }),
);
