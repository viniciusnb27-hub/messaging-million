import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const source = () =>
  readFile(resolve(process.cwd(), "supabase/functions/asaas-balance-read/index.ts"), "utf8");

describe("Asaas balance read", () => {
  it("is a C-Level-only, live, read-only balance request", async () => {
    const functionSource = await source();
    expect(functionSource).toContain('rpc("eva_finance_my_access"');
    expect(functionSource).toContain('gateway_mode !== "live"');
    expect(functionSource).toContain('method: "GET"');
    expect(functionSource).toContain("`${asaasApiBaseUrl()}/finance/balance`");
    expect(functionSource).toContain("balanceCents");
  });

  it("keeps provider credentials and the full provider payload off the client", async () => {
    const functionSource = await source();
    expect(functionSource).toContain("p_limit: 30");
    expect(functionSource).not.toContain("accessToken");
    expect(functionSource).not.toContain("providerResponse.text");
    expect(functionSource).not.toContain("return payload");
  });
});
