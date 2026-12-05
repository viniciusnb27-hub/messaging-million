import { describe, expect, it, vi } from "vitest";
import { processClinicFinancialSyncBatch } from "../../supabase/functions/_shared/clinic-financial-sync-worker";

const empresaId = "00000000-0000-4000-8000-000000000001";
const productId = "00000000-0000-4000-8000-000000000002";
const syncId = "00000000-0000-4000-8000-000000000003";
const clientId = "00000000-0000-4000-8000-000000000004";
const defaultAgentId = "00000000-0000-4000-8000-000000000005";
const version = "a".repeat(64);
const coverageUntil = "2026-11-07T00:00:00.000Z";

function record(overrides: Record<string, unknown> = {}) {
  return {
    syncId,
    id: syncId,
    empresaId,
    productId,
    clientId,
    financialVersion: version,
    version,
    status: "CLAIMED",
    financialStatus: "PAGANTE",
    providerPlanId: 204,
    coverageUntil,
    cpf: "52998224725",
    name: "Paciente",
    email: null,
    phone: null,
    providerPatientId: "77",
    trialId: null,
    holderCpf: null,
    providerBaseUrl: "https://portal.mobimedical.com.br",
    defaultAgentId,
    allowCreate: false,
    ...overrides,
  };
}

function dependencies(
  claimed: unknown[],
  complete: (args: Record<string, unknown>) => unknown = () => ({ status: "VERIFIED" }),
) {
  const rpc = vi.fn(async (name: string, args?: Record<string, unknown>) => {
    if (name === "eva_clinic_financial_sync_claim_batch")
      return { data: { records: claimed }, error: null };
    return { data: complete(args ?? {}), error: null };
  });
  const providerCalls: Array<{ url: URL; method: string; body?: any }> = [];
  const fetcher: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input));
    const method = (init.method ?? "GET").toUpperCase();
    const body = init.body ? JSON.parse(String(init.body)) : undefined;
    providerCalls.push({ url, method, body });
    const json = (value: unknown) =>
      new Response(JSON.stringify(value), { headers: { "content-type": "application/json" } });
    if (url.pathname.endsWith("filter-patients/"))
      return json({
        count: 1,
        next: null,
        previous: null,
        results: [
          {
            id: 77,
            cpf: "52998224725",
            name: "Paciente",
            status: "ACTIVE",
            is_holder: true,
            holder_cpf: null,
            plan_id: 204,
            plan_expiry_date: "2026-11-06",
            tags: [10],
            extra_fields: { eva_client_id: clientId },
          },
        ],
      });
    if (url.pathname.endsWith("patient-tags/"))
      return json({
        count: 4,
        next: null,
        previous: null,
        results: [
          { id: 10, name: "Pagante" },
          { id: 11, name: "Atrasado" },
          { id: 12, name: "Cancelado" },
          { id: 13, name: "Degustação" },
        ],
      });
    return json({ ok: true });
  };
  const resolveConfig = vi.fn(async () => ({
    base: "https://portal.mobimedical.com.br",
    token: "secret",
  }));
  return { deps: { service: { rpc }, fetcher, resolveConfig }, rpc, providerCalls, resolveConfig };
}

describe("clinic financial sync batch worker", () => {
  it("validates the whole claim before any provider request", async () => {
    const mock = dependencies([
      record(),
      record({ id: "bad-company", empresaId: "00000000-0000-4000-8000-000000000099" }),
    ]);
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    // The foreign-scope row is isolated; the good row is still processed.
    expect(result).toMatchObject({ claimed: 1, verified: 1, invalid: 1 });
    expect(mock.rpc).toHaveBeenCalledWith("eva_clinic_financial_sync_claim_batch", {
      p_limit: 25,
      p_empresa_id: empresaId,
      p_product_id: productId,
    });
  });

  it("isolates a row with invalid CPF or plan and still syncs the others", async () => {
    const badSyncId = "00000000-0000-4000-8000-0000000000a1";
    const planSyncId = "00000000-0000-4000-8000-0000000000a2";
    const mock = dependencies([
      record({ syncId: badSyncId, id: badSyncId, cpf: "11111111111" }),
      record(),
      record({ syncId: planSyncId, id: planSyncId, providerPlanId: 999 }),
    ]);
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    expect(result).toMatchObject({ claimed: 1, verified: 1, invalid: 2 });
    const completions = mock.rpc.mock.calls.filter(
      ([name]) => name === "eva_clinic_financial_sync_complete",
    );
    const statusOf = (id: string) =>
      completions.find(([, args]) => (args as Record<string, unknown>).p_sync_id === id)?.[1] as
        | Record<string, unknown>
        | undefined;
    expect(statusOf(syncId)?.p_status).toBe("VERIFIED");
    // Isolated rows of this scope go back to UNKNOWN with no provider receipt.
    expect(statusOf(badSyncId)).toMatchObject({ p_status: "UNKNOWN", p_receipt_hash: null });
    expect(statusOf(planSyncId)).toMatchObject({ p_status: "UNKNOWN", p_receipt_hash: null });
  });

  it("never touches a bad row that belongs to another company", async () => {
    const otherSync = "00000000-0000-4000-8000-0000000000b1";
    const mock = dependencies([
      record({
        syncId: otherSync,
        id: otherSync,
        empresaId: "00000000-0000-4000-8000-000000000099",
      }),
    ]);
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    expect(result).toMatchObject({ claimed: 0, invalid: 1 });
    expect(
      mock.rpc.mock.calls.some(([name]) => name === "eva_clinic_financial_sync_complete"),
    ).toBe(false);
  });

  it("still fails the batch when the same sync id is claimed twice", async () => {
    const mock = dependencies([record(), record()]);
    await expect(
      processClinicFinancialSyncBatch(mock.deps, { empresaId, productId }),
    ).rejects.toThrow("clinic_financial_sync_claim_invalid");
    expect(mock.providerCalls).toHaveLength(0);
  });

  it("verifies an UNKNOWN record that LSX already matches with GET only", async () => {
    const mock = dependencies([record({ status: "UNKNOWN" })]);
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    expect(result).toMatchObject({ claimed: 1, verified: 1, unknown: 0, externalEffects: false });
    expect(mock.providerCalls.every((call) => call.method === "GET")).toBe(true);
    expect(mock.rpc).toHaveBeenCalledWith(
      "eva_clinic_financial_sync_complete",
      expect.objectContaining({
        p_status: "VERIFIED",
        p_sync_id: syncId,
        p_version: version,
      }),
    );
  });

  it("applies an UNKNOWN suspension again instead of reading it forever", async () => {
    // One LSX timeout left this life UNKNOWN; the company is now overdue and
    // LSX still shows it ACTIVE with plan 204. The retry must inactivate it.
    const mock = dependencies([
      record({
        status: "UNKNOWN",
        financialStatus: "ATRASADO",
        providerPlanId: null,
        coverageUntil: null,
      }),
    ]);
    const lsx = {
      status: "ACTIVE",
      plan_id: 204 as number | null,
      plan_expiry_date: "2026-11-06" as string | null,
      tags: [10],
    };
    const base = mock.deps.fetcher;
    mock.deps.fetcher = async (input, init = {}) => {
      const url = new URL(String(input));
      const method = (init.method ?? "GET").toUpperCase();
      if (url.pathname.endsWith("update-patient/")) {
        const body = JSON.parse(String(init.body));
        lsx.plan_id = body.plan_id === 0 ? null : body.plan_id;
        lsx.plan_expiry_date = null;
        lsx.tags = body.tags;
      }
      if (url.pathname.endsWith("toggle-patient-status/"))
        lsx.status = JSON.parse(String(init.body)).active ? "ACTIVE" : "INACTIVE";
      const response = await base(input, init);
      if (method === "GET" && url.pathname.endsWith("filter-patients/")) {
        const page = await response.json();
        page.results = page.results.map((row: Record<string, unknown>) => ({ ...row, ...lsx }));
        return new Response(JSON.stringify(page), {
          headers: { "content-type": "application/json" },
        });
      }
      return response;
    };
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    expect(result).toMatchObject({ claimed: 1, verified: 1, unknown: 0, externalEffects: true });
    expect(lsx).toMatchObject({ status: "INACTIVE", plan_id: null, tags: [11] });
    expect(mock.providerCalls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(
      false,
    );
  });

  it("does not report a superseded compare-and-set result as verified", async () => {
    const mock = dependencies([record()], () => ({ status: "SUPERSEDED" }));
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    expect(result).toMatchObject({
      claimed: 1,
      verified: 0,
      superseded: 1,
      externalEffects: false,
    });
  });

  it("does not report a malformed completion acknowledgement as verified", async () => {
    const mock = dependencies([record()], () => null);
    const result = await processClinicFinancialSyncBatch(mock.deps, { empresaId, productId });
    expect(result).toMatchObject({ claimed: 1, verified: 0, unknown: 1 });
  });

  it("marks an uncommitted provider receipt UNKNOWN when completion fails", async () => {
    const calls: Array<{ name: string; args?: Record<string, unknown> }> = [];
    const service = {
      rpc: vi.fn(async (name: string, args?: Record<string, unknown>) => {
        calls.push({ name, args });
        if (name === "eva_clinic_financial_sync_claim_batch")
          return { data: { records: [record()] }, error: null };
        if (args?.p_status === "VERIFIED") return { data: null, error: new Error("version race") };
        return { data: { status: "UNKNOWN" }, error: null };
      }),
    };
    const mock = dependencies([]);
    const result = await processClinicFinancialSyncBatch(
      {
        ...mock.deps,
        service,
      },
      { empresaId, productId },
    );
    expect(result).toMatchObject({ verified: 0, unknown: 1 });
    expect(
      calls
        .filter((item) => item.name === "eva_clinic_financial_sync_complete")
        .map((item) => item.args?.p_status),
    ).toEqual(["VERIFIED", "UNKNOWN"]);
  });
});
