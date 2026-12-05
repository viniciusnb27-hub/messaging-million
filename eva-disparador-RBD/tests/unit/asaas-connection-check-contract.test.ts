import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const source = () =>
  readFile(resolve(process.cwd(), "supabase/functions/asaas-connection-check/index.ts"), "utf8");

describe("Asaas connection check", () => {
  it("is a C-Level-only, production-only read request", async () => {
    const functionSource = await source();
    expect(functionSource).toContain('rpc("eva_finance_my_access"');
    expect(functionSource).toContain('gateway_mode !== "live"');
    expect(functionSource).toContain('method: "GET"');
    expect(functionSource).toContain("`${asaasApiBaseUrl()}/myAccount`");
  });

  it("rate limits the request and never returns account or credential material", async () => {
    const functionSource = await source();
    expect(functionSource).toContain("p_limit: 3");
    expect(functionSource).toContain("p_window_seconds: 3600");
    expect(functionSource).not.toContain("providerResponse.json");
    expect(functionSource).not.toContain("accessToken");
    expect(functionSource).not.toContain("accountId");
  });
});
