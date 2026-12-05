import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { exportJWK, generateKeyPair, SignJWT } from "jose";
import { z } from "zod";

import { createMcpHttpHandlers, defineMcp, defineTool } from "@/lib/mcp/runtime";

const issuer = "https://project.supabase.co/auth/v1";
const jwksUri = `${issuer}/.well-known/jwks.json`;
const origin = "https://crm.example.com";

let privateKey: CryptoKey;
let jwks: { keys: unknown[] };

const seenTokens: Array<string | undefined> = [];
const echo = defineTool({
  name: "echo",
  title: "Echo",
  description: "Echo the input text back.",
  inputSchema: { text: z.string().min(1) },
  annotations: { readOnlyHint: true },
  handler: async ({ text }, context) => {
    seenTokens.push(context.getToken());
    return { content: [{ type: "text", text }] };
  },
});

const handlers = createMcpHttpHandlers(
  defineMcp({
    name: "eva-mcp",
    title: "EVA",
    version: "test",
    auth: { issuer, jwksUri, acceptedAudiences: ["authenticated"] },
    tools: [echo],
  }),
  { resourcePath: "/mcp", metadataPath: "/.well-known/oauth-protected-resource" },
);

async function token(overrides: { aud?: string; iss?: string; exp?: string } = {}) {
  return new SignJWT({ role: "authenticated" })
    .setProtectedHeader({ alg: "ES256", kid: "k1", typ: "JWT" })
    .setSubject("user-1")
    .setIssuer(overrides.iss ?? issuer)
    .setAudience(overrides.aud ?? "authenticated")
    .setIssuedAt()
    .setExpirationTime(overrides.exp ?? "5m")
    .sign(privateKey);
}

beforeAll(async () => {
  const pair = await generateKeyPair("ES256");
  privateKey = pair.privateKey;
  jwks = { keys: [{ ...(await exportJWK(pair.publicKey)), kid: "k1", alg: "ES256", use: "sig" }] };
  vi.spyOn(globalThis, "fetch").mockImplementation(async (input) => {
    const url = input instanceof Request ? input.url : String(input);
    if (url === jwksUri) return Response.json(jwks);
    throw new Error(`unexpected fetch ${url}`);
  });
});

afterEach(() => {
  seenTokens.length = 0;
});

describe("EVA MCP runtime", () => {
  it("advertises the public resource and Supabase issuer", async () => {
    const response = await handlers.protectedResourceMetadata(
      new Request(`${origin}/.well-known/oauth-protected-resource`),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({
      resource: `${origin}/mcp`,
      authorization_servers: [issuer],
      bearer_methods_supported: ["header"],
      resource_name: "EVA",
    });
  });

  it("challenges requests without a bearer token", async () => {
    const response = await handlers.listTools(new Request(`${origin}/.mcp/list-tools`));
    expect(response.status).toBe(401);
    expect(response.headers.get("WWW-Authenticate")).toBe(
      `Bearer realm="mcp", resource_metadata="${origin}/.well-known/oauth-protected-resource"`,
    );
    expect(response.headers.get("Access-Control-Allow-Origin")).toBe("*");
  });

  it("rejects tokens with the wrong audience, issuer or expiry", async () => {
    for (const bad of [
      await token({ aud: "anon" }),
      await token({ iss: "https://evil.example/auth/v1" }),
      await token({ exp: "-10m" }),
    ]) {
      const response = await handlers.invokeTool(
        new Request(`${origin}/.mcp/invoke-tool/echo`, {
          method: "POST",
          headers: { Authorization: `Bearer ${bad}` },
          body: JSON.stringify({ text: "oi" }),
        }),
        "echo",
      );
      expect(response.status).toBe(401);
      expect(response.headers.get("WWW-Authenticate")).toContain('error="invalid_token"');
    }
    expect(seenTokens).toEqual([]);
  });

  it("lists tools with JSON schema for a valid token", async () => {
    const response = await handlers.listTools(
      new Request(`${origin}/.mcp/list-tools`, {
        headers: { Authorization: `Bearer ${await token()}` },
      }),
    );
    expect(response.status).toBe(200);
    const body = await response.json();
    expect(body.server).toEqual({ name: "eva-mcp", version: "test", title: "EVA" });
    expect(body.tools[0]).toMatchObject({
      name: "echo",
      inputSchema: { type: "object", required: ["text"] },
    });
  });

  it("validates input and forwards the verified token to the tool", async () => {
    const valid = await token();
    const invoke = (body: unknown) =>
      handlers.invokeTool(
        new Request(`${origin}/.mcp/invoke-tool/echo`, {
          method: "POST",
          headers: { Authorization: `Bearer ${valid}` },
          body: JSON.stringify(body),
        }),
        "echo",
      );

    expect((await invoke({ text: "" })).status).toBe(400);
    const ok = await invoke({ text: "oi" });
    expect(ok.status).toBe(200);
    expect(await ok.json()).toEqual({ content: [{ type: "text", text: "oi" }] });
    expect(seenTokens).toEqual([valid]);
  });

  it("serves tools/call over the Streamable HTTP transport", async () => {
    const response = await handlers.mcp(
      new Request(`${origin}/mcp`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${await token()}`,
          "content-type": "application/json",
          accept: "application/json, text/event-stream",
        },
        body: JSON.stringify({
          jsonrpc: "2.0",
          id: 1,
          method: "tools/call",
          params: { name: "echo", arguments: { text: "oi" } },
        }),
      }),
    );
    expect(response.status).toBe(200);
    expect(await response.text()).toContain('"text":"oi"');
  });
});
