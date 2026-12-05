import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { withForwardedHttpsOrigin, withPublicOrigin } from "@/lib/mcp/forwarded-request";

describe("MCP OAuth public origin", () => {
  it("preserves the public HTTPS scheme after TLS termination", () => {
    const request = new Request(
      "http://crm.yattatecnologia.com/.well-known/oauth-protected-resource",
      {
        headers: { "x-forwarded-proto": "https" },
      },
    );

    expect(withForwardedHttpsOrigin(request).url).toBe(
      "https://crm.yattatecnologia.com/.well-known/oauth-protected-resource",
    );
  });

  it("rebuilds the public origin without the internal port", () => {
    const request = new Request("http://127.0.0.1:3000/mcp", {
      headers: { "x-forwarded-proto": "https", "x-forwarded-host": "crm.yattatecnologia.com" },
    });

    expect(withPublicOrigin(request).url).toBe("https://crm.yattatecnologia.com/mcp");
  });

  it("does not trust unexpected forwarding values", () => {
    const request = new Request("http://crm.yattatecnologia.com/mcp", {
      headers: { "x-forwarded-proto": "ftp" },
    });

    expect(withForwardedHttpsOrigin(request)).toBe(request);
  });

  it("preserves HTTPS across deploy and rollback proxy hops", () => {
    for (const script of [
      "scripts/deploy-production-vps.sh",
      "scripts/deploy-production-ui-only-vps.sh",
      "scripts/rollback-production-vps.sh",
    ]) {
      expect(readFileSync(script, "utf8")).toContain("header_up X-Forwarded-Proto https");
    }
  });
});
