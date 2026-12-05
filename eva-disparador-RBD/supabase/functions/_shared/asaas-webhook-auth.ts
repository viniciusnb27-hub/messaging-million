export type AsaasWebhookContext = { empresaId: string; accountRef: string };

type WebhookConnection = AsaasWebhookContext & {
  token: string;
  environment: "sandbox" | "production";
  enabled: boolean;
};

const MAX_CONNECTIONS_BYTES = 65_536;
const MAX_CONNECTIONS = 64;
// Asaas-generated webhook tokens can be longer than the 255-char identifiers.
const MAX_TOKEN_LENGTH = 1024;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function unavailable(): never {
  // Keep secret/configuration detail out of the public webhook surface.
  throw new Error("asaas_webhook_auth_unavailable");
}

type ConfigInvalidReason =
  | "environment"
  | "size"
  | "json"
  | "array"
  | "entry"
  | "entry_token"
  | "entry_empresa"
  | "entry_account"
  | "entry_env"
  | "entry_enabled";

// Says why the server secret was refused without ever logging its values.
function configInvalid(reason: ConfigInvalidReason, token?: unknown): never {
  console.error(
    JSON.stringify({
      event: "asaas_webhook_config_invalid",
      reason,
      tokenLength: typeof token === "string" ? token.length : null,
    }),
  );
  return unavailable();
}

function isIdentifier(value: unknown, maxLength = 255): value is string {
  return (
    typeof value === "string" &&
    value.length > 0 &&
    value.length <= maxLength &&
    !/\s|\p{Cc}/u.test(value)
  );
}

function configuredEnvironment(): "sandbox" | "production" {
  const value = Deno.env.get("EVA_ASAAS_ENVIRONMENT");
  if (value === "sandbox" || value === "production") return value;
  return configInvalid("environment");
}

function parseConnections(environment: "sandbox" | "production"): WebhookConnection[] {
  const raw = Deno.env.get("EVA_ASAAS_WEBHOOK_CONNECTIONS");
  if (!raw || new TextEncoder().encode(raw).byteLength > MAX_CONNECTIONS_BYTES)
    return configInvalid("size");

  let values: unknown;
  try {
    values = JSON.parse(raw);
  } catch {
    return configInvalid("json");
  }
  if (!Array.isArray(values) || values.length === 0 || values.length > MAX_CONNECTIONS) {
    return configInvalid("array");
  }

  const connections: WebhookConnection[] = [];
  for (const value of values) {
    if (!value || typeof value !== "object" || Array.isArray(value)) return configInvalid("entry");
    const entry = value as Record<string, unknown>;
    if (!isIdentifier(entry.token, MAX_TOKEN_LENGTH))
      return configInvalid("entry_token", entry.token);
    if (!uuid.test(String(entry.empresaId ?? "")))
      return configInvalid("entry_empresa", entry.token);
    if (!isIdentifier(entry.accountRef)) return configInvalid("entry_account", entry.token);
    if (entry.environment !== "sandbox" && entry.environment !== "production")
      return configInvalid("entry_env", entry.token);
    if (typeof entry.enabled !== "boolean") return configInvalid("entry_enabled", entry.token);
    if (entry.environment === environment) {
      connections.push({
        token: entry.token,
        empresaId: entry.empresaId as string,
        accountRef: entry.accountRef,
        environment: entry.environment,
        enabled: entry.enabled,
      });
    }
  }
  return connections;
}

function unambiguousConnections(environment: "sandbox" | "production") {
  const connections = parseConnections(environment);
  for (const field of ["token", "accountRef", "empresaId"] as const) {
    if (new Set(connections.map((connection) => connection[field])).size !== connections.length)
      return null;
  }
  return connections;
}

/** Server-only operator mapping without exposing its webhook token. */
export function resolveConfiguredAsaasConnection(
  empresaId: string,
  accountRef: string,
): AsaasWebhookContext | null {
  if (!uuid.test(empresaId) || !isIdentifier(accountRef)) return null;
  const connections = unambiguousConnections(configuredEnvironment());
  if (!connections) return null;
  const matches = connections.filter(
    (connection) =>
      connection.enabled &&
      connection.empresaId === empresaId &&
      connection.accountRef === accountRef,
  );
  return matches.length === 1 ? { empresaId, accountRef } : null;
}

/** The legacy runtime vault token is global, so a balance read must not guess
 * which of several companies/accounts owns it. Never return token material.
 * The connection must belong to the configured environment: production in
 * production, sandbox in homologation (the adapters already call the sandbox
 * API there), never a mix. */
export function resolveSingleProductionAsaasConnection(
  empresaId: string,
): AsaasWebhookContext | null {
  if (!uuid.test(empresaId)) return null;
  const connections = unambiguousConnections(configuredEnvironment());
  if (!connections) return null;
  const enabled = connections.filter((connection) => connection.enabled);
  if (enabled.length !== 1 || enabled[0].empresaId !== empresaId) return null;
  return { empresaId, accountRef: enabled[0].accountRef };
}

async function sha256(value: string): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)));
}

function equalBytes(left: Uint8Array, right: Uint8Array): boolean {
  let difference = left.length ^ right.length;
  const length = Math.max(left.length, right.length);
  for (let index = 0; index < length; index += 1) {
    difference |= (left[index % left.length] ?? 0) ^ (right[index % right.length] ?? 0);
  }
  return difference === 0;
}

/**
 * Resolves an inbound token only from the server secret. The mapping is an
 * operator-verified connection authority, not an outbound-provider enablement.
 */
export async function authenticateAsaasWebhook(
  request: Request,
): Promise<AsaasWebhookContext | null> {
  const header = request.headers.get("asaas-access-token");
  if (!isIdentifier(header, MAX_TOKEN_LENGTH) || header.includes(",")) return null;

  const connections = parseConnections(configuredEnvironment());
  const tokens = new Set<string>();
  const accounts = new Set<string>();
  const empresas = new Set<string>();
  for (const connection of connections) {
    if (
      tokens.has(connection.token) ||
      accounts.has(connection.accountRef) ||
      empresas.has(connection.empresaId)
    ) {
      return null;
    }
    tokens.add(connection.token);
    accounts.add(connection.accountRef);
    empresas.add(connection.empresaId);
  }

  const supplied = await sha256(header);
  const matches = await Promise.all(
    connections.map(async (connection) => ({
      connection,
      matches: equalBytes(supplied, await sha256(connection.token)),
    })),
  );
  const selected = matches.filter(({ connection, matches }) => connection.enabled && matches);
  if (selected.length !== 1) return null;
  return {
    empresaId: selected[0].connection.empresaId,
    accountRef: selected[0].connection.accountRef,
  };
}
