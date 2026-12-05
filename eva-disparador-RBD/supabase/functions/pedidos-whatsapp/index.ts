import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  connectInstance,
  createInstance,
  disconnectInstance,
  getInstanceStatus,
} from "../_shared/whatsappProvider.ts";
import { configureAuthenticatedWebhook } from "../_shared/webhookAuth.ts";
import { createServiceClient, getDeviceCredentials } from "../_shared/request-security.ts";
import { createWhatsappHandler, type InstancePort, type RpcClient } from "./core.ts";

// Conexão do WhatsApp da loja (MobiPedidos, Trem 1). verify_jwt = false: o JWT é validado aqui e
// o dono/gerente no banco. Desligada até EVA_PEDIDOS_WHATSAPP_ENABLED=true.
// Reaproveita os helpers de whatsappProvider (os mesmos que device-create-instance/device-connect
// usam); nenhum comportamento dos chamadores atuais muda.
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

function userClient(authorization: string): RpcClient | null {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_ANON_KEY");
  if (!url || !key) return null;
  return createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
    db: { schema: "pedidos" },
  }) as unknown as RpcClient;
}

async function authenticate(authorization: string): Promise<{ userId: string } | null> {
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_ANON_KEY");
  if (!url || !key) return null;
  const client = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: authorization } },
  });
  const { data, error } = await client.auth.getUser();
  return error || !data.user ? null : { userId: data.user.id };
}

async function loadDevice(admin: ReturnType<typeof createServiceClient>, deviceId: string) {
  const { data: device } = await admin
    .from("devices")
    .select("id, provider, instance_name, status, phone_number")
    .eq("id", deviceId)
    .single();
  if (!device) throw Object.assign(new Error("MP-WA-404-DEVICE"), { status: 404 });
  const credentials = await getDeviceCredentials(admin, deviceId);
  return { device, active: { ...device, ...credentials } };
}

const webhookUrl = () => `${Deno.env.get("SUPABASE_URL")}/functions/v1/uazapi-webhook`;

const instances: InstancePort = {
  async createInstance({ restaurantId, empresaId, userId }) {
    const admin = createServiceClient();
    const apiUrl = (Deno.env.get("UAZAPI_URL") ?? "").replace(/\/+$/, "");
    const adminToken = Deno.env.get("UAZAPI_ADMIN_TOKEN") ?? "";
    if (!apiUrl || !adminToken) throw new Error("MP-WA-503-PROVIDER_CONFIG");
    const instanceName = `mp-${restaurantId.slice(0, 8)}-${Math.random().toString(36).slice(2, 6)}`;
    const created = await createInstance({
      provider: "uazapi",
      instance_name: instanceName,
      api_url: apiUrl,
      admin_token: adminToken,
    });
    if (!created.instance_token)
      throw Object.assign(new Error("MP-WA-502-NO_TOKEN"), { status: 502 });

    const { data: device, error } = await admin
      .from("devices")
      .insert({
        user_id: userId,
        name: `MobiPedidos ${restaurantId.slice(0, 8)}`,
        provider: "uazapi",
        instance_name: instanceName,
        status: "connecting",
      })
      .select("id")
      .single();
    if (error || !device) throw new Error("MP-WA-500-DEVICE_INSERT");
    const rollback = async () => {
      await admin.from("devices").delete().eq("id", device.id);
    };
    const { error: credError } = await admin.rpc("upsert_device_credentials_for_service", {
      p_device_id: device.id,
      p_api_url: apiUrl,
      p_api_token: null,
      p_admin_token: adminToken,
      p_instance_token: created.instance_token,
    });
    if (credError) {
      await rollback();
      throw new Error("MP-WA-500-CREDENTIALS");
    }
    const { error: assignError } = await admin
      .from("device_empresa_assignments")
      .insert({ device_id: device.id, empresa_id: empresaId, assigned_by: userId });
    if (assignError) {
      await rollback();
      throw new Error("MP-WA-500-ASSIGN");
    }
    const { active } = await loadDevice(admin, device.id);
    await configureAuthenticatedWebhook(admin, active as never, webhookUrl());
    return { deviceId: device.id as string };
  },

  async connect(deviceId) {
    const admin = createServiceClient();
    const { active } = await loadDevice(admin, deviceId);
    const result = await connectInstance(active);
    await configureAuthenticatedWebhook(admin, active as never, webhookUrl());
    await admin
      .from("devices")
      .update(
        result.status === "connected"
          ? { status: "connected", qr_code: null, pair_code: null }
          : { status: "connecting", qr_code: result.qr_code, pair_code: result.pair_code },
      )
      .eq("id", deviceId);
    return {
      status: result.status,
      qrCode: result.qr_code,
      pairCode: result.pair_code,
      phone: result.phone_number,
    };
  },

  async status(deviceId) {
    const admin = createServiceClient();
    const { active } = await loadDevice(admin, deviceId);
    const state = await getInstanceStatus(active);
    return { status: state.status, phone: state.phone_number };
  },

  async disconnect(deviceId) {
    const admin = createServiceClient();
    const { active } = await loadDevice(admin, deviceId);
    await disconnectInstance(active);
    await admin
      .from("devices")
      .update({ status: "disconnected", phone_number: null, qr_code: null, pair_code: null })
      .eq("id", deviceId);
  },
};

const origins = (Deno.env.get("PEDIDOS_APP_ORIGINS") ?? "")
  .split(",")
  .map((o) => o.trim())
  .filter((o) => o && o !== "*");

Deno.serve(
  createWhatsappHandler({
    enabled: Deno.env.get("EVA_PEDIDOS_WHATSAPP_ENABLED") === "true",
    authenticate,
    user: userClient,
    service: serviceClient,
    instances,
    allowedOrigins: origins,
    log: (event) => console.error(JSON.stringify(event)),
  }),
);
