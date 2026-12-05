import { adsEnv } from "./ads-credentials.ts";
import { canonicalPhone } from "./phone.ts";
import {
  extractProviderMessageId,
  extractProviderToken,
  normalizeProviderFailure,
  normalizeProviderHealth,
  parseProviderBody,
  sanitizeProviderData,
  type ProviderFailureCategory,
  type ProviderHealthDiagnostic,
  type ProviderOutcome,
  type ProviderResult,
} from "./providerResult.ts";
import {
  createMetaCloudWhatsAppProvider,
  MetaCloudProviderError,
  type OfficialMediaType,
  type OfficialWhatsAppProvider,
  type TemplateMessage,
} from "./providers/whatsapp-meta-cloud.ts";

export type WhatsAppDevice = {
  /** "meta_cloud" = número oficial (WhatsApp Cloud API); instance_name guarda o Phone Number ID. */
  provider?: "evolution" | "uazapi" | "meta_cloud" | string | null;
  api_url?: string | null;
  api_token?: string | null;
  admin_token?: string | null;
  instance_token?: string | null;
  instance_name: string;
  /** Empresa do número (quando a linha veio de devices); escolhe a credencial salva. */
  empresa_id?: string | null;
};

export type WebhookAuthentication = {
  deviceId: string;
  token: string;
  mode: "header" | "url_token";
};

export type SendTextOptions =
  | number
  | {
      presenceDelayMs?: number;
      requestTimeoutMs?: number;
    };

export class ProviderError extends Error {
  outcome: ProviderOutcome;
  category: ProviderFailureCategory;
  code: string;
  details: string[];
  provider: string | null;
  operation: string | null;
  providerStatus: string | null;
  body: unknown;

  constructor(
    public status: number,
    public raw: string,
    message: string,
    metadata: {
      outcome?: ProviderOutcome;
      category?: ProviderFailureCategory;
      code?: string;
      details?: string[];
      provider?: string | null;
      operation?: string | null;
      providerStatus?: string | null;
      body?: unknown;
    } = {},
  ) {
    super(message);
    this.name = "ProviderError";
    this.outcome = metadata.outcome ?? "rejected";
    this.category = metadata.category ?? "unknown";
    this.code = metadata.code ?? "provider_error";
    this.details = metadata.details ?? [];
    this.provider = metadata.provider ?? null;
    this.operation = metadata.operation ?? null;
    this.providerStatus = metadata.providerStatus ?? null;
    this.body = metadata.body;
  }
}

type ProviderRequestResult = {
  response: Response;
  rawText: string;
  data: unknown;
  sanitized: unknown;
};

function providerName(device: WhatsAppDevice) {
  return String(device.provider ?? "evolution").toLowerCase();
}

function readRuntimeEnv(name: string): string | undefined {
  const runtime = globalThis as {
    Deno?: { env?: { get?: (name: string) => string | undefined } };
    process?: { env?: Record<string, string | undefined> };
  };
  return runtime.Deno?.env?.get?.(name) ?? runtime.process?.env?.[name];
}

function isMetaCloud(device: WhatsAppDevice) {
  return providerName(device) === "meta_cloud";
}

/**
 * Número oficial: o token do System User vem do salvo em Integrações → Anúncios para a empresa
 * do número (Vault) ou do segredo WHATSAPP_CLOUD_ACCESS_TOKEN (nunca do navegador). Sem nenhum,
 * nada sai: o envio falha como credencial não configurada.
 */
async function metaCloudProvider(device: WhatsAppDevice): Promise<OfficialWhatsAppProvider> {
  const empresaId = typeof device.empresa_id === "string" ? device.empresa_id : null;
  const { env } = await adsEnv({ empresaId, names: ["WHATSAPP_CLOUD_ACCESS_TOKEN"] });
  const accessToken = env("WHATSAPP_CLOUD_ACCESS_TOKEN") ?? device.api_token ?? "";
  if (!accessToken || !device.instance_name) {
    throw new ProviderError(401, "", "Official WhatsApp number is not configured", {
      outcome: "rejected",
      category: "auth",
      code: "official_number_not_configured",
      provider: "meta_cloud",
      operation: "configure",
    });
  }
  return createMetaCloudWhatsAppProvider({
    config: {
      accessToken,
      phoneNumberId: device.instance_name,
      graphVersion: readRuntimeEnv("WHATSAPP_CLOUD_GRAPH_VERSION"),
      timeoutMs: resolveTimeoutMs(),
    },
  });
}

const META_CATEGORY: Record<string, ProviderFailureCategory> = {
  validation: "validation",
  window_closed: "validation",
  template: "validation",
  auth: "auth",
  licensing: "licensing",
  disconnected: "disconnected",
  rate_limit: "rate_limit",
  unavailable: "unavailable",
  timeout: "timeout",
  unknown: "unknown",
};

/** Erro do adaptador oficial no mesmo formato de erro dos outros provedores. */
async function withMetaCloud<T>(
  device: WhatsAppDevice,
  operation: string,
  run: (provider: OfficialWhatsAppProvider) => Promise<T>,
): Promise<T> {
  const provider = await metaCloudProvider(device);
  try {
    return await run(provider);
  } catch (error) {
    if (!(error instanceof MetaCloudProviderError)) throw error;
    throw new ProviderError(error.status ?? 502, "", `${operation} failed (${error.code})`, {
      outcome: error.outcome === "unknown" ? "unknown" : "rejected",
      category: META_CATEGORY[error.category] ?? "unknown",
      code: error.code,
      details: error.metaCode === null ? [] : [`meta_code:${error.metaCode}`],
      provider: "meta_cloud",
      operation,
    });
  }
}

function unsupportedOnOfficialNumber(operation: string): never {
  throw new ProviderError(409, "", `${operation} is not available for the official number`, {
    outcome: "rejected",
    category: "validation",
    code: "official_number_managed_by_meta",
    details: ["O número oficial é gerenciado no WhatsApp Manager da Meta."],
    provider: "meta_cloud",
    operation,
  });
}

function baseUrl(device: WhatsAppDevice) {
  let value = String(device.api_url ?? "")
    .trim()
    .replace(/\/+$/, "");
  if (!/^https?:\/\//i.test(value)) value = `https://${value}`;
  if (!device.api_url) throw new Error("Device api_url is not configured");
  return value;
}

function resolveTimeoutMs(explicitMs?: number): number {
  if (typeof explicitMs === "number" && explicitMs > 0) return explicitMs;

  const runtime = globalThis as {
    Deno?: { env?: { get?: (name: string) => string | undefined } };
  };
  const raw = runtime.Deno?.env?.get?.("WHATSAPP_PROVIDER_TIMEOUT_MS");
  const parsed = raw ? Number(raw) : NaN;
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 15_000;
}

function stringFromPaths(value: unknown, paths: string[][]): string | null {
  for (const path of paths) {
    let current: unknown = value;
    for (const key of path) {
      if (!current || typeof current !== "object") {
        current = null;
        break;
      }
      current = (current as Record<string, unknown>)[key];
    }
    if (typeof current === "string" && current) return current;
  }
  return null;
}

function qrCode(data: unknown) {
  const value = stringFromPaths(data, [
    ["instance", "qrcode", "base64"],
    ["instance", "qrcode"],
    ["qrcode", "base64"],
    ["qrcode"],
    ["qrCode"],
    ["base64"],
  ]);
  if (!value) return null;
  return value.startsWith("data:image/") ? value : `data:image/png;base64,${value}`;
}

function pairCode(data: unknown) {
  return stringFromPaths(data, [["instance", "paircode"], ["paircode"], ["pairingCode"], ["code"]]);
}

function phoneFromPayload(data: unknown) {
  // UAZAPI 2.6.x also reports the connected account as status.jid.user.
  return stringFromPaths(data, [
    ["instance", "owner"],
    ["owner"],
    ["wid"],
    ["status", "jid", "user"],
  ]);
}

function authHeaders(device: WhatsAppDevice, admin = false) {
  const token = admin
    ? device.admin_token
    : device.provider === "uazapi"
      ? device.instance_token
      : device.api_token;
  if (!token) {
    throw new Error(admin ? "admin_token is not configured" : "Provider token is not configured");
  }
  return {
    "Content-Type": "application/json",
    [admin ? "admintoken" : device.provider === "uazapi" ? "token" : "apikey"]: token,
  };
}

function providerErrorFromFailure(
  device: WhatsAppDevice,
  operation: string,
  failure: ReturnType<typeof normalizeProviderFailure>,
) {
  return new ProviderError(
    failure.httpStatus,
    failure.sanitizedRaw,
    `${operation} failed (${failure.httpStatus})`,
    {
      outcome: failure.outcome,
      category: failure.category,
      code: failure.code,
      details: failure.details,
      provider: providerName(device),
      operation,
      providerStatus: failure.providerStatus,
      body: failure.sanitizedBody,
    },
  );
}

async function performProviderRequest(
  device: WhatsAppDevice,
  label: string,
  url: string,
  init: RequestInit & { timeoutMs?: number },
): Promise<ProviderRequestResult> {
  const controller = new AbortController();
  const externalSignal = init.signal;
  const timeoutId = setTimeout(() => controller.abort(), resolveTimeoutMs(init.timeoutMs));
  const abortListener = () => controller.abort();

  if (externalSignal) {
    if (externalSignal.aborted) controller.abort();
    else externalSignal.addEventListener("abort", abortListener, { once: true });
  }

  try {
    const response = await fetch(url, { ...init, signal: controller.signal });
    const rawText = await response.text();
    const body = parseProviderBody(rawText);
    const failure = response.ok
      ? null
      : normalizeProviderFailure({ status: response.status, rawText });

    console.log(
      JSON.stringify({
        event: "whatsapp_provider_response",
        provider: providerName(device),
        operation: label,
        status: response.status,
        outcome: failure?.outcome ?? "confirmed",
        category: failure?.category ?? "ok",
      }),
    );

    return {
      response,
      rawText,
      data: body.data,
      sanitized: body.sanitized,
    };
  } catch (error) {
    if (error instanceof ProviderError) throw error;

    const failure = normalizeProviderFailure({ error });
    console.log(
      JSON.stringify({
        event: "whatsapp_provider_response",
        provider: providerName(device),
        operation: label,
        status: failure.httpStatus,
        outcome: failure.outcome,
        category: failure.category,
      }),
    );
    throw providerErrorFromFailure(device, label, failure);
  } finally {
    clearTimeout(timeoutId);
    externalSignal?.removeEventListener("abort", abortListener);
  }
}

async function providerFetch(
  device: WhatsAppDevice,
  label: string,
  url: string,
  init: RequestInit & { timeoutMs?: number },
) {
  const result = await performProviderRequest(device, label, url, init);
  if (!result.response.ok) {
    throw providerErrorFromFailure(
      device,
      label,
      normalizeProviderFailure({
        status: result.response.status,
        rawText: result.rawText,
      }),
    );
  }
  return result;
}

function normalizeSendTextOptions(options: SendTextOptions | undefined) {
  if (typeof options === "number") {
    return {
      presenceDelayMs: 0,
      requestTimeoutMs: undefined,
    };
  }

  return {
    presenceDelayMs:
      typeof options?.presenceDelayMs === "number" && options.presenceDelayMs > 0
        ? Math.floor(options.presenceDelayMs)
        : 0,
    requestTimeoutMs:
      typeof options?.requestTimeoutMs === "number" && options.requestTimeoutMs > 0
        ? Math.floor(options.requestTimeoutMs)
        : undefined,
  };
}

function throwUnconfirmedProviderResult(
  device: WhatsAppDevice,
  operation: string,
  payload: unknown,
): never {
  const sanitized = sanitizeProviderData(payload);
  throw new ProviderError(
    502,
    JSON.stringify(sanitized ?? {}),
    `${operation} did not return provider confirmation`,
    {
      outcome: "unknown",
      category: "unknown",
      code: "provider_unconfirmed",
      details: ["Provider response did not include a message id."],
      provider: providerName(device),
      operation,
      body: sanitized,
    },
  );
}

export async function createInstance(device: WhatsAppDevice) {
  if (isMetaCloud(device)) unsupportedOnOfficialNumber("createInstance");
  const uazapi = device.provider === "uazapi";
  const create = (path: string) =>
    performProviderRequest(device, "createInstance", `${baseUrl(device)}${path}`, {
      method: "POST",
      headers: authHeaders(device, uazapi),
      body: JSON.stringify(
        uazapi
          ? { name: device.instance_name }
          : { instanceName: device.instance_name, integration: "WHATSAPP-BAILEYS", qrcode: true },
      ),
    });
  // UAZAPI 2.6 documents POST /instance/create; older servers expose /instance/init.
  let result = await create(uazapi ? "/instance/init" : "/instance/create");
  if (uazapi && (result.response.status === 404 || result.response.status === 405)) {
    result = await create("/instance/create");
  }

  if (!result.response.ok) {
    const failure = normalizeProviderFailure({
      status: result.response.status,
      rawText: result.rawText,
    });

    if (uazapi && failure.category === "duplicate") {
      const instanceToken = extractProviderToken(result.data);
      if (instanceToken) {
        return {
          instance_token: instanceToken,
          qr_code: qrCode(result.data),
          raw: result.sanitized,
        };
      }
    }

    throw providerErrorFromFailure(device, "createInstance", failure);
  }

  const token = extractProviderToken(result.data);
  return {
    instance_token: token,
    qr_code: qrCode(result.data),
    raw: result.sanitized,
  };
}

export async function connectInstance(device: WhatsAppDevice, phoneHint?: string) {
  if (isMetaCloud(device)) unsupportedOnOfficialNumber("connectInstance");
  const uazapi = device.provider === "uazapi";
  const { data, sanitized } = await providerFetch(
    device,
    "connectInstance",
    uazapi
      ? `${baseUrl(device)}/instance/connect`
      : `${baseUrl(device)}/instance/connect/${device.instance_name}`,
    {
      method: uazapi ? "POST" : "GET",
      headers: authHeaders(device),
      ...(uazapi
        ? { body: JSON.stringify(phoneHint ? { phone: canonicalPhone(phoneHint) } : {}) }
        : {}),
    },
  );
  const connected =
    stringFromPaths(data, [["instance", "status"], ["status"]]) === "connected" ||
    (() => {
      const value =
        data && typeof data === "object" ? (data as Record<string, unknown>).loggedIn : null;
      return value === true;
    })();
  const rawPhone = phoneFromPayload(data);
  return {
    status: connected ? ("connected" as const) : ("connecting" as const),
    qr_code: qrCode(data),
    pair_code: pairCode(data),
    phone_number: rawPhone ? canonicalPhone(String(rawPhone)) : undefined,
    diagnostic: normalizeProviderHealth(device.provider, data),
    raw: sanitized,
  };
}

export async function getInstanceStatus(device: WhatsAppDevice) {
  if (isMetaCloud(device)) {
    const status = await withMetaCloud(device, "getInstanceStatus", (provider) =>
      provider.getNumberStatus(),
    );
    const diagnostic: ProviderHealthDiagnostic = {
      state: "connected",
      category: "ok",
      canSend: status.qualityRating !== "RED",
      providerStatus: status.qualityRating,
      message:
        status.qualityRating === "RED"
          ? "Número oficial com qualidade baixa na Meta."
          : "Número oficial ativo na Meta.",
    };
    return {
      status: "connected" as const,
      phone_number: status.displayPhoneNumber
        ? canonicalPhone(status.displayPhoneNumber)
        : undefined,
      diagnostic,
      raw: status,
    };
  }
  const uazapi = device.provider === "uazapi";
  const { data, sanitized } = await providerFetch(
    device,
    "getInstanceStatus",
    uazapi
      ? `${baseUrl(device)}/instance/status`
      : `${baseUrl(device)}/instance/connectionState/${device.instance_name}`,
    { headers: authHeaders(device) },
  );
  const connected = uazapi
    ? stringFromPaths(data, [["instance", "status"], ["status"]]) === "connected" ||
      (() => {
        const value =
          data && typeof data === "object" ? (data as Record<string, unknown>).loggedIn : null;
        return value === true;
      })()
    : stringFromPaths(data, [["instance", "state"]]) === "open";
  const rawPhone = phoneFromPayload(data);
  const diagnostic: ProviderHealthDiagnostic = normalizeProviderHealth(device.provider, data);
  return {
    status: connected ? ("connected" as const) : ("disconnected" as const),
    phone_number: rawPhone ? canonicalPhone(String(rawPhone)) : undefined,
    diagnostic,
    raw: sanitized,
  };
}

export async function disconnectInstance(device: WhatsAppDevice) {
  if (isMetaCloud(device)) unsupportedOnOfficialNumber("disconnectInstance");
  const uazapi = device.provider === "uazapi";
  return providerFetch(
    device,
    "disconnectInstance",
    uazapi
      ? `${baseUrl(device)}/instance/disconnect`
      : `${baseUrl(device)}/instance/logout/${device.instance_name}`,
    {
      method: uazapi ? "POST" : "DELETE",
      headers: authHeaders(device),
      ...(uazapi ? { body: "{}" } : {}),
    },
  );
}

export async function setWebhook(
  device: WhatsAppDevice,
  webhookUrl: string,
  authentication?: WebhookAuthentication,
) {
  if (isMetaCloud(device)) unsupportedOnOfficialNumber("setWebhook");
  const uazapi = device.provider === "uazapi";
  const authenticatedUrl =
    uazapi && authentication?.mode === "url_token"
      ? `${webhookUrl}${webhookUrl.includes("?") ? "&" : "?"}device_id=${encodeURIComponent(authentication.deviceId)}&token=${encodeURIComponent(authentication.token)}`
      : webhookUrl;
  const body = uazapi
    ? {
        url: authenticatedUrl,
        enabled: true,
        // Inbound messages create jobs; message updates reconcile provider acceptance
        // with actual delivery and read receipts in EVA's outbox.
        // Connection events keep EVA's device-health view synchronized with
        // UAZAPI. The webhook only records authenticated health state; it
        // never connects an instance or triggers a message send.
        events: ["messages", "messages_update", "connection", "connection_update"],
        excludeMessages: [],
      }
    : {
        webhook: {
          url: authenticatedUrl,
          enabled: true,
          webhookByEvents: false,
          webhookBase64: false,
          events: ["MESSAGES_UPSERT", "CONNECTION_UPDATE", "MESSAGES_UPDATE"],
          ...(authentication?.mode === "header"
            ? {
                headers: {
                  "x-eva-device-id": authentication.deviceId,
                  "x-eva-webhook-token": authentication.token,
                },
              }
            : {}),
        },
      };
  const call = (path: string) =>
    providerFetch(device, "setWebhook", `${baseUrl(device)}${path}`, {
      method: "POST",
      headers: authHeaders(device),
      body: JSON.stringify(body),
    });
  if (!uazapi) return call(`/webhook/set/${device.instance_name}`);
  try {
    // UAZAPI documents /webhook as the canonical instance webhook endpoint.
    // Some older installations expose only the legacy update endpoint.
    return await call("/webhook");
  } catch (error) {
    if (!(error instanceof ProviderError) || ![404, 405].includes(error.status)) throw error;
    return call("/instance/updateWebhook");
  }
}

export async function sendText(
  device: WhatsAppDevice,
  number: string,
  text: string,
  options?: SendTextOptions,
): Promise<ProviderResult & { ok: true; raw: unknown }> {
  const normalized = normalizeSendTextOptions(options);
  if (isMetaCloud(device)) {
    // Texto livre só dentro da janela de 24 horas; fora dela a Meta recusa (janela_24h_fechada).
    const sent = await withMetaCloud(device, "sendText", (provider) =>
      provider.sendText(number, text),
    );
    return {
      ok: true,
      outcome: "confirmed",
      httpStatus: 200,
      providerCode: null,
      messageId: sent.messageId,
      category: "ok",
      message: "Provider confirmed the message.",
      raw: { messageId: sent.messageId },
    };
  }
  const uazapi = device.provider === "uazapi";
  const body = {
    number: uazapi ? canonicalPhone(number) : number.replace(/@.*$/, ""),
    text,
    ...(normalized.presenceDelayMs > 0 ? { delay: normalized.presenceDelayMs } : {}),
  };
  const { response, data, sanitized } = await providerFetch(
    device,
    "sendText",
    uazapi
      ? `${baseUrl(device)}/send/text`
      : `${baseUrl(device)}/message/sendText/${device.instance_name}`,
    {
      method: "POST",
      headers: authHeaders(device),
      body: JSON.stringify(body),
      timeoutMs: normalized.requestTimeoutMs,
    },
  );
  const messageId = extractProviderMessageId(data);
  if (!messageId) throwUnconfirmedProviderResult(device, "sendText", data);
  return {
    ok: true,
    outcome: "confirmed",
    httpStatus: response.status,
    providerCode: null,
    messageId,
    category: "ok",
    message: "Provider confirmed the message.",
    raw: sanitized,
  };
}

/**
 * Shows the native WhatsApp composing indicator for receptive replies. This is
 * intentionally best-effort: a transient presence failure must never suppress
 * the customer-facing reply itself.
 */
export async function sendPresence(
  device: WhatsAppDevice,
  number: string,
  delayMs = 1200,
): Promise<void> {
  if (device.provider !== "uazapi") return;

  await providerFetch(device, "sendPresence", `${baseUrl(device)}/message/presence`, {
    method: "POST",
    headers: authHeaders(device),
    body: JSON.stringify({
      number: canonicalPhone(number),
      presence: "composing",
      delay: Math.max(0, Math.floor(delayMs)),
    }),
    timeoutMs: Math.min(resolveTimeoutMs(), 5_000),
  });
}

export async function sendMedia(
  device: WhatsAppDevice,
  number: string,
  mediaUrl: string,
  type: string,
  caption = "",
) {
  if (isMetaCloud(device)) {
    const mediaType: OfficialMediaType = ["image", "video", "audio", "document"].includes(type)
      ? (type as OfficialMediaType)
      : type === "ptt" || type === "myaudio"
        ? "audio"
        : "image";
    const sent = await withMetaCloud(device, "sendMedia", (provider) =>
      provider.sendMedia(number, { type: mediaType, link: mediaUrl, caption }),
    );
    return {
      ok: true,
      outcome: "confirmed" as const,
      messageId: sent.messageId,
      raw: { messageId: sent.messageId },
    };
  }
  const uazapi = device.provider === "uazapi";
  const normalizedType = uazapi
    ? ["image", "video", "audio", "myaudio", "ptt", "document"].includes(type)
      ? type
      : "image"
    : ["image", "video", "audio", "document"].includes(type)
      ? type
      : type === "ptt" || type === "myaudio"
        ? "audio"
        : "image";
  const { data, sanitized } = await providerFetch(
    device,
    "sendMedia",
    uazapi
      ? `${baseUrl(device)}/send/media`
      : `${baseUrl(device)}/message/sendMedia/${device.instance_name}`,
    {
      method: "POST",
      headers: authHeaders(device),
      body: JSON.stringify(
        uazapi
          ? { number: canonicalPhone(number), type: normalizedType, file: mediaUrl, text: caption }
          : {
              number: number.replace(/@.*$/, ""),
              mediatype: normalizedType,
              media: mediaUrl,
              caption,
              ...(normalizedType === "document" ? { fileName: caption || "document" } : {}),
            },
      ),
    },
  );
  const messageId = extractProviderMessageId(data);
  if (!messageId) throwUnconfirmedProviderResult(device, "sendMedia", data);
  return { ok: true, outcome: "confirmed" as const, messageId, raw: sanitized };
}

/**
 * Template aprovado (HSM) com variáveis. Só o número oficial manda template; é o único envio
 * permitido fora da janela de 24 horas. UAZAPI e Evolution recusam.
 */
export async function sendTemplate(
  device: WhatsAppDevice,
  number: string,
  template: TemplateMessage,
): Promise<ProviderResult & { ok: true; raw: unknown }> {
  if (!isMetaCloud(device)) {
    throw new ProviderError(409, "", "sendTemplate requires the official number", {
      outcome: "rejected",
      category: "validation",
      code: "template_requires_official_number",
      provider: providerName(device),
      operation: "sendTemplate",
    });
  }
  const sent = await withMetaCloud(device, "sendTemplate", (provider) =>
    provider.sendTemplate(number, template),
  );
  return {
    ok: true,
    outcome: "confirmed",
    httpStatus: 200,
    providerCode: null,
    messageId: sent.messageId,
    category: "ok",
    message: "Provider confirmed the message.",
    raw: { messageId: sent.messageId },
  };
}

/** Marca como lida no número oficial. Nos outros provedores não faz nada. */
export async function markAsRead(
  device: WhatsAppDevice,
  providerMessageId: string,
): Promise<{ marked: boolean }> {
  if (!isMetaCloud(device)) return { marked: false };
  await withMetaCloud(device, "markAsRead", (provider) => provider.markAsRead(providerMessageId));
  return { marked: true };
}
