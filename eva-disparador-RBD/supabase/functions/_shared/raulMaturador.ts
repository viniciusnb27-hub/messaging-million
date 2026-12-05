export type RaulRuntimeProvider = "evolution" | "uazapi";
export type RaulOperation = "provision" | "remove";

export type RaulReceipt = {
  ok: true;
  operation: RaulOperation;
  provider: RaulRuntimeProvider;
  status: number;
  responseKind: "json" | "text" | "empty";
};

export class RaulMaturadorError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    public readonly category:
      | "configuration"
      | "validation"
      | "authentication"
      | "rate_limit"
      | "timeout"
      | "unavailable"
      | "rejected"
      | "unknown",
    message: string,
    public readonly operation: RaulOperation | null = null,
    public readonly provider: RaulRuntimeProvider | null = null,
  ) {
    super(message);
    this.name = "RaulMaturadorError";
  }
}

type Runtime = {
  Deno?: {
    env?: {
      get?: (name: string) => string | undefined;
    };
  };
};

type CallOptions = {
  timeoutMs?: number;
};

function readEnv(name: string): string {
  const runtime = globalThis as Runtime;
  const value = runtime.Deno?.env?.get?.(name)?.trim();
  if (!value) {
    throw new RaulMaturadorError(
      500,
      "raul_configuration_missing",
      "configuration",
      "Integração Raul não configurada.",
    );
  }
  return value;
}

function requiredText(value: string, code: string, message: string): string {
  const normalized = String(value ?? "").trim();
  if (!normalized) {
    throw new RaulMaturadorError(400, code, "validation", message);
  }
  return normalized;
}

function httpsUrl(value: string, code: string): string {
  let parsed: URL;
  try {
    parsed = new URL(value);
  } catch {
    throw new RaulMaturadorError(500, code, "configuration", "URL segura não configurada.");
  }
  if (parsed.protocol !== "https:") {
    throw new RaulMaturadorError(500, code, "configuration", "URL segura não configurada.");
  }
  parsed.pathname = parsed.pathname.replace(/\/+$/, "");
  return parsed.toString().replace(/\/$/, "");
}

function providerBaseUrl(provider: RaulRuntimeProvider): string {
  return httpsUrl(
    readEnv(provider === "evolution" ? "EVOLUTION_URL" : "UAZAPI_URL"),
    "raul_provider_url_invalid",
  );
}

function webhookUrl(operation: RaulOperation): string {
  return httpsUrl(
    readEnv(operation === "provision" ? "AUTOMIND_CONNECT_URL" : "AUTOMIND_DISCONNECT_URL"),
    "raul_webhook_url_invalid",
  );
}

function basicAuthorization(): string {
  const configured = readEnv("AUTOMIND_BASIC_AUTH");
  if (/\r|\n/.test(configured)) {
    throw new RaulMaturadorError(
      500,
      "raul_basic_auth_invalid",
      "configuration",
      "Autenticação Raul inválida.",
    );
  }

  if (/^Basic\s+[A-Za-z0-9+/]+={0,2}$/i.test(configured)) return configured;
  if (!configured.includes(":")) {
    throw new RaulMaturadorError(
      500,
      "raul_basic_auth_invalid",
      "configuration",
      "Autenticação Raul inválida.",
    );
  }

  try {
    return `Basic ${btoa(configured)}`;
  } catch {
    throw new RaulMaturadorError(
      500,
      "raul_basic_auth_invalid",
      "configuration",
      "Autenticação Raul inválida.",
    );
  }
}

function resolveTimeoutMs(explicit?: number): number {
  return typeof explicit === "number" && Number.isFinite(explicit) && explicit > 0
    ? Math.floor(explicit)
    : 15_000;
}

function responseKind(response: Response, raw: string): RaulReceipt["responseKind"] {
  if (!raw) return "empty";
  const contentType = response.headers.get("content-type")?.toLowerCase() ?? "";
  if (contentType.includes("application/json")) return "json";
  try {
    JSON.parse(raw);
    return "json";
  } catch {
    return "text";
  }
}

function upstreamFailure(
  response: Response,
  operation: RaulOperation,
  provider: RaulRuntimeProvider,
): RaulMaturadorError {
  if (response.status === 401 || response.status === 403) {
    return new RaulMaturadorError(
      response.status,
      "raul_auth_rejected",
      "authentication",
      "Credencial do orquestrador rejeitada.",
      operation,
      provider,
    );
  }
  if (response.status === 429) {
    return new RaulMaturadorError(
      429,
      "raul_rate_limited",
      "rate_limit",
      "Limite temporário do orquestrador.",
      operation,
      provider,
    );
  }
  if (response.status >= 500) {
    return new RaulMaturadorError(
      response.status,
      "raul_upstream_unavailable",
      "unavailable",
      "Orquestrador temporariamente indisponível.",
      operation,
      provider,
    );
  }
  return new RaulMaturadorError(
    response.status,
    "raul_request_rejected",
    "rejected",
    "Orquestrador rejeitou a operação.",
    operation,
    provider,
  );
}

async function callRaul(
  operation: RaulOperation,
  provider: RaulRuntimeProvider,
  body: Record<string, string>,
  options: CallOptions = {},
): Promise<RaulReceipt> {
  const endpoint = webhookUrl(operation);
  const authorization = basicAuthorization();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), resolveTimeoutMs(options.timeoutMs));

  try {
    const response = await fetch(endpoint, {
      method: "POST",
      headers: {
        Authorization: authorization,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
      signal: controller.signal,
    });

    // The source contract defines no stable semantic response schema. Consume
    // the body only to classify the transport receipt; never return or log it.
    const raw = await response.text();
    if (!response.ok) throw upstreamFailure(response, operation, provider);

    return {
      ok: true,
      operation,
      provider,
      status: response.status,
      responseKind: responseKind(response, raw),
    };
  } catch (error) {
    if (error instanceof RaulMaturadorError) throw error;
    if (error instanceof DOMException && error.name === "AbortError") {
      throw new RaulMaturadorError(
        504,
        "raul_upstream_timeout",
        "timeout",
        "O orquestrador excedeu o tempo de resposta.",
        operation,
        provider,
      );
    }
    throw new RaulMaturadorError(
      502,
      "raul_upstream_failure",
      "unknown",
      "Falha segura ao acessar o orquestrador.",
      operation,
      provider,
    );
  } finally {
    clearTimeout(timer);
  }
}

function assertRuntimeProvider(provider: string): RaulRuntimeProvider {
  const normalized = String(provider ?? "")
    .trim()
    .toLowerCase();
  if (normalized !== "evolution" && normalized !== "uazapi") {
    // Raul also documents WAHA, but EVA does not yet own a governed WAHA
    // credential/lifecycle boundary. Keep it fail-closed until that exists.
    throw new RaulMaturadorError(
      400,
      "raul_provider_not_supported",
      "validation",
      "Provider não suportado nesta operação.",
    );
  }
  return normalized;
}

export async function provisionRaulInstance(
  input: {
    provider: string;
    instanceName: string;
    token: string;
  },
  options: CallOptions = {},
): Promise<RaulReceipt> {
  const provider = assertRuntimeProvider(input.provider);
  const instanceName = requiredText(
    input.instanceName,
    "raul_instance_name_required",
    "Nome da instância obrigatório.",
  );
  const token = requiredText(input.token, "raul_token_required", "Token da instância obrigatório.");
  const url = providerBaseUrl(provider);

  return callRaul(
    "provision",
    provider,
    {
      provider,
      url,
      instancia: instanceName,
      token,
    },
    options,
  );
}

export async function removeRaulInstance(
  input: {
    provider: string;
    instanceName: string;
  },
  options: CallOptions = {},
): Promise<RaulReceipt> {
  const provider = assertRuntimeProvider(input.provider);
  const instanceName = requiredText(
    input.instanceName,
    "raul_instance_name_required",
    "Nome da instância obrigatório.",
  );
  const url = providerBaseUrl(provider);

  return callRaul(
    "remove",
    provider,
    {
      url,
      instancia: instanceName,
    },
    options,
  );
}
