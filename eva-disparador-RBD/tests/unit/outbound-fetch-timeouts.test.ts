import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8").replace(/\r\n/g, "\n");
const callsAfter = (source: string, marker: string) => {
  const start = source.indexOf(marker);
  expect(start, marker).toBeGreaterThanOrEqual(0);
  return source.slice(start, source.indexOf("});", start));
};

describe("outbound calls are bounded in time", () => {
  it("portal-session bounds the SSO check and the magic-link call", () => {
    const server = read("src/server.ts");
    expect(server).toContain("const PORTAL_SESSION_UPSTREAM_TIMEOUT_MS = 10_000;");
    for (const marker of ["/api/sso/validate`", "/auth/v1/admin/generate_link`"])
      expect(callsAfter(server, marker)).toContain(
        "signal: AbortSignal.timeout(PORTAL_SESSION_UPSTREAM_TIMEOUT_MS)",
      );
  });

  it("the MCP Supabase calls time out", () => {
    // A chamada ao eden-runtime saiu com a lápide 410 (16/11); resta só a do Supabase.
    const mcp = read("src/lib/mcp/supabase.ts");
    expect(mcp.match(/signal: AbortSignal\.timeout\(30_000\)/g)).toHaveLength(1);
  });
});
