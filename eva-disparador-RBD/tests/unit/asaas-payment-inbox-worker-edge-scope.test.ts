import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

describe("Asaas inbox worker Edge scope wiring", () => {
  it("resolves scoped authorization only from server environment and the singleton connection", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/asaas-payment-inbox-worker/index.ts"),
      "utf8",
    );
    expect(source).toContain("resolveSingleProductionAsaasConnection");
    expect(source).toContain('Deno.env.get("EVA_ASAAS_INBOX_WORKER_SCOPED_AUTHORIZATION")');
    expect(source).toContain("processAsaasPaymentInboxWithScopedAuthorization(");
    expect(source).toContain("...MOBIMEDICAL_ASAAS_INBOX_SCOPE");
    expect(source).not.toMatch(/request\.json\(|new URL\(request\.url/);
  });
});
