import { McpServer } from "@modelcontextprotocol/sdk/server/mcp.js";
import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import {
  getParseErrorMessage,
  objectFromShape,
  safeParseAsync,
} from "@modelcontextprotocol/sdk/server/zod-compat.js";
import type { ZodRawShapeCompat } from "@modelcontextprotocol/sdk/server/zod-compat.js";
import { toJsonSchemaCompat } from "@modelcontextprotocol/sdk/server/zod-json-schema-compat.js";
import type { CallToolResult, ToolAnnotations } from "@modelcontextprotocol/sdk/types.js";
import { createRemoteJWKSet, decodeProtectedHeader, errors as joseErrors, jwtVerify } from "jose";
import type { JWTPayload } from "jose";
import type { z } from "zod";

/**
 * EVA's own MCP runtime: tool definitions, OAuth bearer verification against
 * the Supabase Auth JWKS, the Streamable HTTP transport and the REST
 * companions (/.mcp/list-tools, /.mcp/invoke-tool/$tool). It keeps the wire
 * contract of the previous vendor adapter so existing MCP clients keep working,
 * and it never sends usage telemetry to third parties.
 */

export type McpToolShape = Record<string, z.ZodType>;
export type McpToolArgs<Shape extends McpToolShape> = { [K in keyof Shape]: z.output<Shape[K]> };

// The SDK type-checks against its own zod copy; the runtime schemas are the same zod v4 objects.
const sdkShape = (shape: McpToolShape) => shape as unknown as ZodRawShapeCompat;

export type McpToolResult = {
  content?: CallToolResult["content"];
  structuredContent?: Record<string, unknown>;
  isError?: boolean;
};

export class McpToolContext {
  readonly #token: string | undefined;
  readonly #claims: JWTPayload | undefined;

  constructor(auth?: { token: string; claims: JWTPayload }) {
    this.#token = auth?.token;
    this.#claims = auth?.claims;
  }

  /** The verified bearer token. Pass it to downstream APIs; never return or log it. */
  getToken(): string | undefined {
    return this.#token;
  }

  /** The verified user id (the token `sub`). */
  getUserId(): string | undefined {
    return typeof this.#claims?.sub === "string" ? this.#claims.sub : undefined;
  }

  /** The full verified JWT claims. */
  getClaims(): JWTPayload | undefined {
    return this.#claims;
  }
}

export interface McpToolDefinition<Shape extends McpToolShape = McpToolShape> {
  readonly name: string;
  readonly title: string;
  readonly description: string;
  readonly inputSchema: Shape;
  readonly annotations?: ToolAnnotations;
  // Method syntax keeps handlers with narrower args assignable to the erased list type.
  handler(
    args: McpToolArgs<Shape>,
    context: McpToolContext,
  ): McpToolResult | Promise<McpToolResult>;
}

export type McpOAuthConfig = {
  issuer: string;
  jwksUri: string;
  acceptedAudiences: readonly string[];
};

export type McpServerDefinition = {
  readonly name: string;
  readonly title: string;
  readonly version: string;
  readonly instructions?: string;
  readonly auth: McpOAuthConfig;
  readonly tools: readonly McpToolDefinition[];
};

export function defineTool<Shape extends McpToolShape>(
  tool: McpToolDefinition<Shape>,
): McpToolDefinition<Shape> {
  return Object.freeze(tool);
}

export function defineMcp(definition: McpServerDefinition): McpServerDefinition {
  const seen = new Set<string>();
  for (const tool of definition.tools) {
    if (seen.has(tool.name)) throw new Error(`eva-mcp: duplicate tool name "${tool.name}"`);
    seen.add(tool.name);
  }
  return Object.freeze({
    ...definition,
    auth: Object.freeze({ ...definition.auth, issuer: trimSlash(definition.auth.issuer) }),
    tools: Object.freeze([...definition.tools]),
  });
}

// ---------------------------------------------------------------------------
// OAuth bearer verification
// ---------------------------------------------------------------------------

const JWT_ALGORITHMS = ["RS256", "RS384", "RS512", "ES256", "ES384", "ES512", "EdDSA"];
const ACCESS_TOKEN_TYPS = ["at+jwt", "JWT"];
const CLOCK_TOLERANCE_SECONDS = 30;
const JWKS_TIMEOUT_MS = 5_000;

const JSON_HEADERS = { "Content-Type": "application/json" };
const CORS_EXPOSE_HEADERS = "WWW-Authenticate, Mcp-Session-Id, Mcp-Protocol-Version";
const CORS_ALLOW_HEADERS =
  "Authorization, Content-Type, Mcp-Session-Id, Mcp-Protocol-Version, Last-Event-ID";

class TokenRejectedError extends Error {}

type AuthResult = { ok: true; context: McpToolContext } | { ok: false; response: Response };

function trimSlash(value: string) {
  return value.replace(/\/+$/, "");
}

function parseBearerToken(request: Request): string | undefined {
  const match = /^Bearer\s+(.+)$/i.exec(request.headers.get("Authorization")?.trim() ?? "");
  const token = match?.[1]?.trim();
  if (!token || /\s/.test(token)) return undefined;
  return token;
}

function quoteParam(value: string) {
  const sanitized = value.replace(/\p{Cc}/gu, "");
  return `"${sanitized.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
}

/** JOSE failures caused by the token itself; anything else is a server/JWKS problem. */
function isTokenFailure(error: unknown) {
  return (
    error instanceof TokenRejectedError ||
    error instanceof joseErrors.JWTExpired ||
    error instanceof joseErrors.JWTClaimValidationFailed ||
    error instanceof joseErrors.JWTInvalid ||
    error instanceof joseErrors.JWSInvalid ||
    error instanceof joseErrors.JWSSignatureVerificationFailed ||
    error instanceof joseErrors.JWKSNoMatchingKey ||
    error instanceof joseErrors.JWKSMultipleMatchingKeys ||
    error instanceof joseErrors.JOSEAlgNotAllowed ||
    error instanceof joseErrors.JOSENotSupported
  );
}

function createAuthorizer(definition: McpServerDefinition, metadataPath: string) {
  const { issuer, acceptedAudiences } = definition.auth;
  const keySet = createRemoteJWKSet(new URL(definition.auth.jwksUri), {
    timeoutDuration: JWKS_TIMEOUT_MS,
  });

  const challenge = (request: Request, status: 401, error?: string, description?: string) => {
    const params = [
      `realm=${quoteParam("mcp")}`,
      `resource_metadata=${quoteParam(new URL(metadataPath, request.url).toString())}`,
    ];
    if (error) params.push(`error=${quoteParam(error)}`);
    if (description) params.push(`error_description=${quoteParam(description)}`);
    return new Response(JSON.stringify({ error: "unauthorized" }), {
      status,
      headers: {
        ...JSON_HEADERS,
        "WWW-Authenticate": `Bearer ${params.join(", ")}`,
        "Cache-Control": "no-store",
      },
    });
  };

  return async (request: Request): Promise<AuthResult> => {
    const token = parseBearerToken(request);
    if (!token) return { ok: false, response: challenge(request, 401) };

    try {
      let typ: unknown;
      try {
        typ = decodeProtectedHeader(token).typ;
      } catch {
        throw new TokenRejectedError("Malformed JWT header");
      }
      if (typeof typ !== "string" || !ACCESS_TOKEN_TYPS.includes(typ)) {
        throw new TokenRejectedError("Access token typ header is not accepted");
      }

      const { payload } = await jwtVerify(token, keySet, {
        issuer: [issuer, `${issuer}/`],
        audience: [...acceptedAudiences],
        algorithms: JWT_ALGORITHMS,
        requiredClaims: ["sub", "exp"],
        clockTolerance: CLOCK_TOLERANCE_SECONDS,
      });
      if (typeof payload.sub !== "string" || payload.sub.trim() === "") {
        throw new TokenRejectedError("token subject claim must be a non-empty string");
      }
      return { ok: true, context: new McpToolContext({ token, claims: payload }) };
    } catch (error) {
      if (isTokenFailure(error)) {
        const description =
          error instanceof TokenRejectedError ? error.message : "Invalid access token";
        return { ok: false, response: challenge(request, 401, "invalid_token", description) };
      }
      console.error("[eva-mcp] auth configuration error", describeError(error));
      return {
        ok: false,
        response: new Response(JSON.stringify({ error: "oauth configuration error" }), {
          status: 500,
          headers: { ...JSON_HEADERS, "Cache-Control": "no-store" },
        }),
      };
    }
  };
}

function describeError(error: unknown) {
  return error instanceof Error
    ? { name: error.name, message: error.message }
    : { value: String(error) };
}

// ---------------------------------------------------------------------------
// HTTP helpers
// ---------------------------------------------------------------------------

function withCors(response: Response) {
  response.headers.set("Access-Control-Allow-Origin", "*");
  response.headers.set("Access-Control-Expose-Headers", CORS_EXPOSE_HEADERS);
  return response;
}

function preflight(allowMethods: string) {
  return new Response(null, {
    status: 204,
    headers: {
      "Access-Control-Allow-Origin": "*",
      "Access-Control-Allow-Methods": allowMethods,
      "Access-Control-Allow-Headers": CORS_ALLOW_HEADERS,
      "Access-Control-Max-Age": "86400",
    },
  });
}

function methodNotAllowed(allow: string) {
  return new Response(JSON.stringify({ error: "method not allowed" }), {
    status: 405,
    headers: { ...JSON_HEADERS, Allow: allow },
  });
}

function jsonError(status: number, body: Record<string, unknown>) {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}

function headOnly(response: Response) {
  return new Response(null, {
    status: response.status,
    statusText: response.statusText,
    headers: response.headers,
  });
}

function shapeToJsonSchema(shape: McpToolShape) {
  try {
    return toJsonSchemaCompat(objectFromShape(sdkShape(shape)));
  } catch {
    return null;
  }
}

async function runTool(tool: McpToolDefinition, args: unknown, context: McpToolContext) {
  const result = await tool.handler(args as McpToolArgs<McpToolShape>, context);
  if (result == null) throw new Error(`tool "${tool.name}" returned no result`);
  return {
    content: result.content ?? [],
    structuredContent: result.structuredContent,
    isError: result.isError,
  };
}

// ---------------------------------------------------------------------------
// Handlers
// ---------------------------------------------------------------------------

export type McpHttpOptions = {
  /** Public path of the MCP endpoint, advertised as the protected resource. */
  resourcePath: string;
  /** Public path of the OAuth protected-resource metadata document. */
  metadataPath: string;
};

export function createMcpHttpHandlers(definition: McpServerDefinition, options: McpHttpOptions) {
  const authorize = createAuthorizer(definition, options.metadataPath);

  const mcp = async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") return preflight("GET, POST, DELETE, OPTIONS");
    const auth = await authorize(request);
    if (!auth.ok) return withCors(auth.response);

    try {
      const server = new McpServer(
        { name: definition.name, version: definition.version, title: definition.title },
        { instructions: definition.instructions },
      );
      for (const tool of definition.tools) {
        server.registerTool(
          tool.name,
          {
            title: tool.title,
            description: tool.description,
            inputSchema: sdkShape(tool.inputSchema),
            annotations: tool.annotations,
          },
          async (args: unknown): Promise<CallToolResult> => {
            try {
              return await runTool(tool, args ?? {}, auth.context);
            } catch {
              return { content: [{ type: "text", text: "tool execution failed" }], isError: true };
            }
          },
        );
      }
      const transport = new WebStandardStreamableHTTPServerTransport({
        sessionIdGenerator: undefined,
      });
      await server.connect(transport);
      return withCors(await transport.handleRequest(request));
    } catch (error) {
      console.error("[eva-mcp] transport error", describeError(error));
      return withCors(
        Response.json(
          { jsonrpc: "2.0", id: null, error: { code: -32603, message: "internal error" } },
          { status: 500 },
        ),
      );
    }
  };

  const listTools = async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") return preflight("GET, HEAD, OPTIONS");
    const auth = await authorize(request);
    if (!auth.ok) return withCors(auth.response);
    if (request.method !== "GET" && request.method !== "HEAD") {
      return withCors(methodNotAllowed("GET, HEAD, OPTIONS"));
    }
    const response = Response.json({
      server: { name: definition.name, version: definition.version, title: definition.title },
      tools: definition.tools.map((tool) => ({
        name: tool.name,
        title: tool.title,
        description: tool.description,
        annotations: tool.annotations,
        inputSchema: shapeToJsonSchema(tool.inputSchema),
        outputSchema: null,
      })),
    });
    return withCors(request.method === "HEAD" ? headOnly(response) : response);
  };

  const invokeTool = async (request: Request, toolName: string): Promise<Response> => {
    if (request.method === "OPTIONS") return preflight("POST, OPTIONS");
    const auth = await authorize(request);
    if (!auth.ok) return withCors(auth.response);
    if (request.method !== "POST") return withCors(methodNotAllowed("POST, OPTIONS"));

    const tool = definition.tools.find((candidate) => candidate.name === toolName);
    if (!tool) {
      return withCors(jsonError(404, { error: `unknown tool: ${String(toolName).slice(0, 256)}` }));
    }

    let rawArgs: unknown = {};
    const text = await request.text();
    if (text) {
      try {
        rawArgs = JSON.parse(text);
      } catch {
        return withCors(jsonError(400, { error: "invalid JSON body" }));
      }
    }

    const parsed = await safeParseAsync(objectFromShape(sdkShape(tool.inputSchema)), rawArgs);
    if (!parsed.success) {
      return withCors(
        jsonError(400, { error: "validation failed", details: getParseErrorMessage(parsed.error) }),
      );
    }

    try {
      return withCors(Response.json(await runTool(tool, parsed.data, auth.context)));
    } catch {
      return withCors(jsonError(500, { error: "handler threw", tool: toolName }));
    }
  };

  const protectedResourceMetadata = async (request: Request): Promise<Response> => {
    if (request.method === "OPTIONS") return preflight("GET, HEAD, OPTIONS");
    if (request.method !== "GET" && request.method !== "HEAD") {
      return withCors(methodNotAllowed("GET, HEAD, OPTIONS"));
    }
    const resource = new URL(options.resourcePath, request.url);
    resource.search = "";
    resource.hash = "";
    const response = Response.json(
      {
        resource: trimSlash(resource.toString()),
        authorization_servers: [definition.auth.issuer],
        bearer_methods_supported: ["header"],
        resource_name: definition.title,
      },
      { headers: { "Cache-Control": "public, max-age=300", Vary: "Host" } },
    );
    return withCors(request.method === "HEAD" ? headOnly(response) : response);
  };

  return { mcp, listTools, invokeTool, protectedResourceMetadata };
}
