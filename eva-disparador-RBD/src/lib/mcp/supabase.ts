import type { McpToolContext as ToolContext } from "./runtime";

const DEFAULT_SUPABASE_URL = "https://cuzhggjtfamlhdvbzafj.supabase.co";

function supabaseUrl() {
  return (
    process.env.SUPABASE_URL?.trim() ||
    process.env.VITE_SUPABASE_URL?.trim() ||
    DEFAULT_SUPABASE_URL
  ).replace(/\/+$/, "");
}

function publishableKey() {
  return (
    process.env.SUPABASE_PUBLISHABLE_KEY?.trim() ||
    process.env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim() ||
    process.env.SUPABASE_ANON_KEY?.trim()
  );
}

export function requireMcpToken(context: ToolContext) {
  const token = context.getToken();
  if (!token) throw new Error("MCP_AUTH_REQUIRED");
  return token;
}

function headers(context: ToolContext) {
  const token = requireMcpToken(context);
  const key = publishableKey();
  if (!key) throw new Error("MCP_SUPABASE_PUBLISHABLE_KEY_MISSING");
  return {
    Authorization: `Bearer ${token}`,
    apikey: key,
    "content-type": "application/json",
  };
}

async function parseResponse(response: Response) {
  const body = await response.json().catch(() => ({}));
  if (!response.ok) {
    const message =
      body && typeof body === "object" && "message" in body
        ? String(body.message)
        : `Supabase request failed (${response.status})`;
    throw new Error(message);
  }
  return body;
}

export async function invokeRpc(context: ToolContext, name: string, body: Record<string, unknown>) {
  const response = await fetch(`${supabaseUrl()}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: headers(context),
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(30_000),
  });
  return parseResponse(response);
}

type McpPolicy = {
  server_key?: unknown;
  tool_name?: unknown;
  state_mode?: unknown;
  enabled?: unknown;
};

/**
 * Applies an explicit Control Plane decision when one exists for the current
 * tenant/tool. Existing read-only tools remain usable until a C-Level policy
 * is created; once present, DENY and disabled policies are enforced by the
 * same authenticated transport used by real MCP clients.
 */
export async function enforceMcpToolPolicy(
  context: ToolContext,
  empresaId: string,
  toolName: string,
): Promise<void> {
  const snapshot = (await invokeRpc(context, "eva_mcp_control_snapshot", {
    p_empresa_id: empresaId,
  })) as { policies?: unknown };
  const policies = Array.isArray(snapshot.policies) ? snapshot.policies : [];
  const policy = policies.find((candidate): candidate is McpPolicy => {
    if (!candidate || typeof candidate !== "object") return false;
    const row = candidate as McpPolicy;
    return row.server_key === "eva-mcp" && row.tool_name === toolName;
  });

  if (!policy) return;
  if (policy.enabled !== true || policy.state_mode !== "READ") {
    throw new Error("MCP_TOOL_DENIED_BY_POLICY");
  }
}
