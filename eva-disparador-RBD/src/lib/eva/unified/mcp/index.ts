/**
 * Governed command contract for the unified EVA MCP surface.
 *
 * This is deliberately an execution-free boundary. It does not import or
 * alter the transport/registry and cannot authorize a generic data sink.
 */

export const KNOWN_READ_ONLY_TOOLS = ["echo", "finance_summary", "academy_snapshot"] as const;

export type KnownReadOnlyTool = (typeof KNOWN_READ_ONLY_TOOLS)[number];

export type McpTenantPolicy = Readonly<{
  tenantId: string;
  allowedTenants: readonly string[];
  enabled?: boolean;
}>;

export type GovernedMcpCommand = Readonly<{
  kind: "mcp.command";
  tool: string;
  tenantId: string;
  input: Readonly<Record<string, unknown>>;
}>;

export type GovernedMcpEnvelope = Readonly<{
  kind: "mcp.command";
  tool: KnownReadOnlyTool;
  tenantId: string;
  input: Readonly<Record<string, unknown>>;
  externalEffects: false;
}>;

export type McpDecision = Readonly<{
  allowed: boolean;
  reason:
    | "allowed_read_only"
    | "mcp_disabled"
    | "tenant_required"
    | "tenant_not_allowed"
    | "unknown_tool"
    | "command_only"
    | "unsafe_capability";
  envelope: GovernedMcpEnvelope | null;
  externalEffects: false;
}>;

const UNSAFE_FIELD =
  /(?:sql|mutation|write|insert|update|delete|payment|payout|provider|dispatch|send|transfer|execute)/i;
const UNSAFE_TOOL =
  /(?:sql|payment|payout|provider|mutation|write|execute|dispatch|send|transfer)/i;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

const hasUnsafeKey = (value: unknown): boolean => {
  if (!isRecord(value)) return false;
  return Object.entries(value).some(
    ([key, nested]) => UNSAFE_FIELD.test(key) || hasUnsafeKey(nested),
  );
};

export function isKnownReadOnlyTool(tool: unknown): tool is KnownReadOnlyTool {
  return typeof tool === "string" && (KNOWN_READ_ONLY_TOOLS as readonly string[]).includes(tool);
}

export function createGovernedMcpEnvelope(
  command: GovernedMcpCommand,
  policy: McpTenantPolicy,
): GovernedMcpEnvelope | null {
  return evaluateGovernedMcpCommand(command, policy).envelope;
}

export function evaluateGovernedMcpCommand(command: unknown, policy: McpTenantPolicy): McpDecision {
  const deny = (reason: McpDecision["reason"]): McpDecision => ({
    allowed: false,
    reason,
    envelope: null,
    externalEffects: false,
  });

  if (policy.enabled === false) return deny("mcp_disabled");
  if (!policy.tenantId.trim()) return deny("tenant_required");
  if (!policy.allowedTenants.includes(policy.tenantId)) return deny("tenant_not_allowed");
  if (!isRecord(command)) return deny("command_only");
  if (command.kind !== "mcp.command") return deny("command_only");
  if (typeof command.tenantId !== "string" || !command.tenantId.trim())
    return deny("tenant_required");
  if (command.tenantId !== policy.tenantId) return deny("tenant_not_allowed");
  if (!isKnownReadOnlyTool(command.tool)) return deny("unknown_tool");
  if (!isRecord(command.input) || hasUnsafeKey(command.input) || UNSAFE_TOOL.test(command.tool))
    return deny("unsafe_capability");

  return {
    allowed: true,
    reason: "allowed_read_only",
    envelope: {
      kind: "mcp.command",
      tool: command.tool,
      tenantId: command.tenantId,
      input: { ...command.input },
      externalEffects: false,
    },
    externalEffects: false,
  };
}
