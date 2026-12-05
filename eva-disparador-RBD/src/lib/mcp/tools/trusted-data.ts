import { defineTool } from "../runtime";
import { z } from "zod";

import type { PublicDataCapability } from "@/lib/eva/public-data/types";

const trustedDataInput = {
  tenant_id: z.string().trim().min(1).max(128).describe("Tenant/empresa context for this read."),
  actor_id: z
    .string()
    .trim()
    .min(1)
    .max(128)
    .describe("Authenticated actor context for this read."),
  input: z.record(z.string(), z.unknown()).describe("Capability-specific normalized lookup input."),
  trace_id: z
    .string()
    .trim()
    .min(8)
    .max(128)
    .optional()
    .describe("Existing trace id, when continuing a governed request."),
};

type TrustedDataInput = {
  tenant_id: string;
  actor_id: string;
  input: Record<string, unknown>;
  trace_id?: string;
};

type TrustedDataGatewayResponse = {
  data?: unknown;
  metadata?: {
    capability?: PublicDataCapability;
    provider?: string;
    authority?: string;
    evidence_id?: string;
    provenance?: unknown;
    [key: string]: unknown;
  };
  error?: string;
};

export const TRUSTED_DATA_MCP_CAPABILITIES = Object.freeze({
  lookup_company: "company.cnpj.lookup",
  lookup_postal_code: "postal.cep.lookup_v2",
  get_business_calendar: "calendar.holidays",
  lookup_bank: "banking.banks",
  get_economic_context: "economic.rates",
} as const);

export type TrustedDataMcpToolName = keyof typeof TRUSTED_DATA_MCP_CAPABILITIES;

function gatewayUrl(env: NodeJS.ProcessEnv = process.env): string {
  const configured = env.EVA_TRUSTED_DATA_GATEWAY_URL?.trim();
  if (configured) return configured.replace(/\/+$/, "");

  const supabaseUrl = env.SUPABASE_URL?.trim().replace(/\/+$/, "");
  if (!supabaseUrl) throw new Error("trusted_data_gateway_unavailable");
  return `${supabaseUrl}/functions/v1/eva-public-data`;
}

function assertCapability(
  toolName: TrustedDataMcpToolName,
  capability: string,
): asserts capability is PublicDataCapability {
  if (TRUSTED_DATA_MCP_CAPABILITIES[toolName] !== capability)
    throw new Error("mcp_capability_mismatch");
}

function assertNoProviderAddress(input: Record<string, unknown>) {
  if (["url", "endpoint", "provider", "provider_url"].some((key) => key in input)) {
    throw new Error("provider_address_not_allowed");
  }
}

function summarizeForAgent(capability: PublicDataCapability, value: unknown): unknown {
  if (capability === "company.cnpj.lookup" || !value || typeof value !== "object") return value;
  if (Array.isArray(value)) {
    return value.slice(0, 100).map((entry) => summarizeForAgent(capability, entry));
  }
  const record = value as Record<string, unknown>;
  const allowedByCapability: Record<string, string[]> = {
    "postal.cep.lookup_v2": ["cep", "state", "city", "street", "neighborhood", "ibge"],
    "calendar.holidays": ["date", "name", "type"],
    "banking.banks": ["ispb", "name", "code"],
    "economic.rates": ["nome", "valor", "data_referencia"],
    "economic.fx": ["moeda", "valor", "data"],
  };
  const allowed = allowedByCapability[capability] ?? [];
  return Object.fromEntries(
    allowed.filter((key) => key in record).map((key) => [key, record[key]]),
  );
}

export async function invokeTrustedData(
  toolName: TrustedDataMcpToolName,
  args: TrustedDataInput,
  options: { env?: NodeJS.ProcessEnv; fetchImpl?: typeof fetch } = {},
) {
  const capability = TRUSTED_DATA_MCP_CAPABILITIES[toolName];
  assertCapability(toolName, capability);
  assertNoProviderAddress(args.input);
  const fetchImpl = options.fetchImpl ?? fetch;
  const traceId = args.trace_id ?? crypto.randomUUID();
  const response = await fetchImpl(gatewayUrl(options.env), {
    method: "POST",
    cache: "no-store",
    headers: {
      accept: "application/json",
      "content-type": "application/json",
      "x-eva-mcp-actor-id": args.actor_id,
      ...(options.env?.MCP_TRUSTED_DATA_AUTH_TOKEN
        ? { authorization: `Bearer ${options.env.MCP_TRUSTED_DATA_AUTH_TOKEN}` }
        : {}),
    },
    body: JSON.stringify({
      empresa_id: args.tenant_id,
      capability,
      input: args.input,
      trace_id: traceId,
      mode: "LIVE_READ",
    }),
  });
  const payload = (await response.json().catch(() => ({}))) as TrustedDataGatewayResponse;
  if (!response.ok) throw new Error(payload.error ?? `trusted_data_gateway_${response.status}`);

  return {
    data: summarizeForAgent(capability, payload.data ?? null),
    capability,
    tenant_id: args.tenant_id,
    actor_id: args.actor_id,
    trace_id: traceId,
    provenance: payload.metadata ?? null,
  };
}

function toolHandler(toolName: TrustedDataMcpToolName) {
  return async (args: TrustedDataInput) => {
    const result = await invokeTrustedData(toolName, args);
    return { content: [{ type: "text" as const, text: JSON.stringify(result) }] };
  };
}

export const lookupCompanyTool = defineTool({
  name: "lookup_company",
  title: "Lookup company",
  description:
    "Look up a company through Trusted Data; YATTA_COFRE_CNPJ remains the primary CNPJ authority.",
  inputSchema: { ...trustedDataInput, input: z.object({ cnpj: z.string().trim().min(1).max(18) }) },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: toolHandler("lookup_company"),
});

export const lookupPostalCodeTool = defineTool({
  name: "lookup_postal_code",
  title: "Lookup postal code",
  description: "Look up a postal code through the Trusted Data Control Plane.",
  inputSchema: { ...trustedDataInput, input: z.object({ cep: z.string().trim().min(1).max(9) }) },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: toolHandler("lookup_postal_code"),
});

export const getBusinessCalendarTool = defineTool({
  name: "get_business_calendar",
  title: "Get business calendar",
  description: "Get public holiday facts through the Trusted Data Control Plane.",
  inputSchema: {
    ...trustedDataInput,
    input: z.object({ year: z.number().int().min(1900).max(2200) }),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: toolHandler("get_business_calendar"),
});

export const lookupBankTool = defineTool({
  name: "lookup_bank",
  title: "Lookup bank",
  description: "Look up public bank reference data through the Trusted Data Control Plane.",
  inputSchema: {
    ...trustedDataInput,
    input: z.object({
      code: z.string().trim().min(1).max(10).optional(),
      ispb: z.string().trim().min(1).max(20).optional(),
    }),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: toolHandler("lookup_bank"),
});

export const getEconomicContextTool = defineTool({
  name: "get_economic_context",
  title: "Get economic context",
  description: "Get public economic reference data through the Trusted Data Control Plane.",
  inputSchema: {
    ...trustedDataInput,
    input: z.object({ source: z.string().trim().max(32).optional() }),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: toolHandler("get_economic_context"),
});

export const trustedDataTools = [
  lookupCompanyTool,
  lookupPostalCodeTool,
  getBusinessCalendarTool,
  lookupBankTool,
  getEconomicContextTool,
] as const;
