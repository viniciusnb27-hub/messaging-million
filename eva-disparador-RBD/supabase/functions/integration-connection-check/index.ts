import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  CONNECTION_CHECK_PROVIDERS,
  runConnectionCheck,
} from "../_shared/integration-connection-check.ts";
import { privateWebhookReceipts } from "../_shared/chip-integration-private-store.ts";
import {
  ADS_CHECK_CHANNELS,
  type AdsCheckChannel,
  runAdsConnectionCheck,
} from "../_shared/ads-connection-check.ts";
import { ADS_CREDENTIAL_NAMES, adsEnv } from "../_shared/ads-credentials.ts";

const PROVIDERS = [...CONNECTION_CHECK_PROVIDERS, ...ADS_CHECK_CHANNELS] as const;
const isAdsChannel = (provider: string): provider is AdsCheckChannel =>
  (ADS_CHECK_CHANNELS as readonly string[]).includes(provider);

const schema = z
  .object({
    empresa_id: z.string().uuid(),
    action: z.enum(["check", "last_events"]),
    provider: z.enum(PROVIDERS).optional(),
  })
  .strict()
  .refine((input) => input.action !== "check" || input.provider, {
    message: "provider required",
  });

function record(value: unknown): Record<string, unknown> {
  if (typeof value === "string") {
    try {
      return record(JSON.parse(value));
    } catch {
      return {};
    }
  }
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : {};
}

const strings = (value: unknown) =>
  Array.isArray(value) ? value.filter((item): item is string => typeof item === "string") : [];

/** Same policy as /admin/integracoes: C-Level/admin, integrations.read, center flag. */
async function requireIntegrationsCLevel(request: Request, empresaId: string) {
  const { data, error } = await createUserClient(request).rpc("eva_my_runtime_context", {
    p_empresa_id: empresaId,
  });
  if (error || !data)
    throw new HttpError(503, "integration_authorization_unavailable", "Acesso não validado.");
  const runtime = record(data);
  const roles = strings(runtime.roles);
  const capabilities = strings(runtime.capabilities);
  const flags = record(runtime.featureFlags);
  if (
    !(roles.includes("admin") || roles.includes("c_level")) ||
    !(capabilities.includes("*") || capabilities.includes("integrations.read")) ||
    !(flags["eva.integrations_center"] === true || flags["eva.integrations_center"] === "true")
  )
    throw new HttpError(403, "forbidden", "Somente C-Level pode verificar integrações.");
}

type LastEvent = { at: string | null; available: boolean };

async function latest(
  query: PromiseLike<{ data: unknown; error: unknown }>,
  column: string,
): Promise<LastEvent> {
  try {
    const { data, error } = await query;
    if (error) return { at: null, available: false };
    const row = Array.isArray(data) ? record(data[0]) : {};
    return {
      at: typeof row[column] === "string" ? (row[column] as string) : null,
      available: true,
    };
  } catch {
    return { at: null, available: false };
  }
}

/** Timestamps only: no payload, contact, patient or amount leaves the database. */
async function lastWebhookEvents(empresaId: string) {
  const service = createServiceClient();
  // Asaas, Salvy and LSX receipts live in private tables: one service-role RPC.
  const [receipts, uazapi, resend] = await Promise.all([
    privateWebhookReceipts(service, empresaId),
    latest(
      service
        .from("conversations")
        .select("last_message_at")
        .eq("empresa_id", empresaId)
        .not("last_message_at", "is", null)
        .order("last_message_at", { ascending: false })
        .limit(1),
      "last_message_at",
    ),
    latest(
      service
        .from("email_delivery_events")
        .select("received_at")
        .order("received_at", { ascending: false })
        .limit(1),
      "received_at",
    ),
  ]);
  return { asaas: receipts.asaas, uazapi, salvy: receipts.salvy, lsx: receipts.lsx, resend };
}

type Service = ReturnType<typeof createServiceClient>;

/**
 * Integrações → Anúncios: credencial salva (Vault) ou env var, uma leitura simples no provedor
 * e o resultado gravado (códigos e origem de cada nome, nunca o valor). Sempre 200: o
 * resultado do teste não é falha da chamada.
 */
async function checkAdsChannel(
  service: Service,
  empresaId: string,
  channel: AdsCheckChannel,
  userId: string,
) {
  const names =
    channel === "conversions"
      ? [...ADS_CREDENTIAL_NAMES.conversions, ...ADS_CREDENTIAL_NAMES.google_ads]
      : ADS_CREDENTIAL_NAMES[channel];
  const { env, sources } = await adsEnv({ empresaId, names });
  let whatsappPhoneNumberId: string | null = null;
  if (channel === "whatsapp_cloud") {
    const { data } = await service
      .from("devices")
      .select("instance_name")
      .eq("empresa_id", empresaId)
      .eq("provider", "meta_cloud")
      .limit(1)
      .maybeSingle();
    whatsappPhoneNumberId = typeof data?.instance_name === "string" ? data.instance_name : null;
  }
  const result = await runAdsConnectionCheck(channel, {
    env,
    fetch: (url, init) => fetch(url, init),
    whatsappPhoneNumberId,
  });
  const channelSources = Object.fromEntries(
    Object.entries(sources).filter(([name]) =>
      (ADS_CREDENTIAL_NAMES[channel] as readonly string[]).includes(name),
    ),
  );
  const { error } = await service.rpc("eva_ads_integration_check_record", {
    p_empresa_id: empresaId,
    p_channel: channel,
    p_state: result.state,
    p_reason: result.reason,
    p_sources: channelSources,
    p_user_id: userId,
  });
  return { ...result, sources: channelSources, recorded: !error };
}

/**
 * C-Level-only, read-only verification of the kept integrations. Credentials
 * stay in this function; the response says only ok/error with a fixed reason.
 */
Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, schema);
    await requireIntegrationsCLevel(request, input.empresa_id);

    if (input.action === "last_events") {
      return jsonResponse(request, 200, {
        generatedAt: new Date().toISOString(),
        events: await lastWebhookEvents(input.empresa_id),
        externalEffects: false,
      });
    }

    const provider = input.provider!;
    const service = createServiceClient();
    const { data: limit, error: limitError } = await service.rpc(
      "consume_public_simulator_rate_limit",
      {
        p_rate_key: `authenticated:integration-connection-check:${provider}:${user.id}`,
        p_limit: 6,
        p_window_seconds: 3600,
      },
    );
    if (limitError || (limit !== true && limit !== "true"))
      throw new HttpError(429, "connection_check_rate_limited", "Limite de verificações atingido.");

    if (isAdsChannel(provider)) {
      return jsonResponse(
        request,
        200,
        await checkAdsChannel(service, input.empresa_id, provider, user.id),
      );
    }

    let clinicBaseUrl: string | null = null;
    if (provider === "lsx") {
      const { data } = await service
        .from("eva_clinic_product_config")
        .select("base_url")
        .eq("empresa_id", input.empresa_id)
        .eq("provider_key", "MOBIMEDICAL")
        .eq("enabled", true)
        .limit(1)
        .maybeSingle();
      clinicBaseUrl = typeof data?.base_url === "string" ? data.base_url : null;
    }

    const result = await runConnectionCheck(provider, {
      env: (name) => Deno.env.get(name),
      fetch: (url, init) => fetch(url, init),
      clinicBaseUrl,
    });
    return jsonResponse(request, result.ok ? 200 : 424, result);
  } catch (error) {
    return errorResponse(request, error);
  }
});
