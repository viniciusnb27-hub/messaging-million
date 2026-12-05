import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  asaasDefaultAccountToken,
  BILLING_ACCOUNT_REQUIRED_CODE,
} from "../../supabase/functions/_shared/asaas-runtime-token.ts";

const MOBI = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
const CELOMAR = "18bd73ac-9160-4556-8166-2f7ba5b06a98";
const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

const service = (allowed: unknown, error: unknown = null) => ({
  rpc: vi.fn(async (name: string) =>
    name === "eva_billing_default_account_allowed"
      ? { data: allowed, error }
      : { data: "fixture-token", error: null },
  ),
});

describe("conta Asaas padrão é da MobiMedical", () => {
  it("MobiMedical recebe a chave da conta padrão, como hoje", async () => {
    const client = service({ allowed: true });
    expect(await asaasDefaultAccountToken(client, MOBI)).toEqual({
      data: "fixture-token",
      error: null,
      refused: false,
    });
    expect(client.rpc).toHaveBeenCalledWith("eva_billing_default_account_allowed", {
      p_empresa_id: MOBI,
    });
  });

  it("outra empresa sem conta própria é recusada antes de ler a chave", async () => {
    const client = service({ allowed: false, reason: "billing_account_required" });
    const result = await asaasDefaultAccountToken(client, CELOMAR);
    expect(result).toMatchObject({ data: null, refused: true });
    expect(result.error).toEqual({ code: BILLING_ACCOUNT_REQUIRED_CODE });
    expect(client.rpc).not.toHaveBeenCalledWith("eva_finance_asaas_runtime_secret");
  });

  it("falha ao conferir não libera a chave (fail-closed)", async () => {
    const client = service(null, { message: "boom" });
    expect(await asaasDefaultAccountToken(client, MOBI)).toMatchObject({
      data: null,
      refused: false,
    });
    expect(client.rpc).toHaveBeenCalledTimes(1);
  });

  it("os checkouts que criam cobrança passam pela regra", () => {
    for (const path of [
      "supabase/functions/eva-finance-sale-checkout/index.ts",
      "supabase/functions/eva-patient-plan-checkout/index.ts",
    ]) {
      const source = read(path);
      expect(source).toContain("asaasDefaultAccountToken(service,");
      expect(source).toContain("BILLING_ACCOUNT_REQUIRED_MESSAGE");
      expect(source).not.toContain("asaasRuntimeToken(service)");
    }
    const migration = read("supabase/migrations/20261031240500_eva_conta_padrao_mobimedical.sql");
    expect(migration).toContain("where l.cnpj = '67043320000108'");
    expect(migration).toContain(
      "grant execute on function public.eva_billing_default_account_allowed(uuid) to service_role;",
    );
  });
});
