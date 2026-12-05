import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  processClinicFinancialSyncBatch,
  type ClinicSuspensionReview,
} from "../../supabase/functions/_shared/clinic-financial-sync-worker";
import {
  clinicSuspensionMode,
  createClinicSuspensionReviewStore,
} from "../../supabase/functions/_shared/clinic-suspension-review-store";

const empresaId = "00000000-0000-4000-8000-000000000001";
const productId = "00000000-0000-4000-8000-000000000002";
const syncId = "00000000-0000-4000-8000-000000000003";
const clientId = "00000000-0000-4000-8000-000000000004";
const defaultAgentId = "00000000-0000-4000-8000-000000000005";
const version = "b".repeat(64);
const cpf = "52998224725";

function overdue(overrides: Record<string, unknown> = {}) {
  return {
    syncId,
    id: syncId,
    empresaId,
    productId,
    clientId,
    financialVersion: version,
    version,
    status: "CLAIMED",
    financialStatus: "ATRASADO",
    providerPlanId: null,
    coverageUntil: null,
    cpf,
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

/** LSX fake: one ACTIVE paid patient; toggle returns 403 when `forbidden`. */
function lsx(options: { forbidden?: boolean; status?: string } = {}) {
  const row: Record<string, unknown> = {
    id: 77,
    cpf,
    name: "Paciente",
    status: options.status ?? "ACTIVE",
    is_holder: true,
    holder_cpf: null,
    plan_id: 204,
    plan_expiry_date: "2026-11-06",
    tags: [10],
    extra_fields: { eva_client_id: clientId },
  };
  const calls: Array<{ path: string; method: string }> = [];
  const json = (value: unknown) =>
    new Response(JSON.stringify(value), { headers: { "content-type": "application/json" } });
  const fetcher: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input));
    const method = (init.method ?? "GET").toUpperCase();
    calls.push({ path: url.pathname, method });
    const body = init.body ? JSON.parse(String(init.body)) : {};
    if (url.pathname.endsWith("filter-patients/"))
      return json({ count: 1, next: null, previous: null, results: [row] });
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
    if (url.pathname.endsWith("update-patient/")) {
      Object.assign(row, { plan_id: body.plan_id, tags: body.tags });
      return json({ ok: true });
    }
    if (url.pathname.endsWith("toggle-patient-status/")) {
      if (options.forbidden) return new Response("", { status: 403 });
      row.status = body.active ? "ACTIVE" : "INACTIVE";
      return json({ ok: true });
    }
    return json({});
  };
  return { fetcher, calls, row };
}

function harness(claimed: unknown[], provider = lsx()) {
  const completions: Array<Record<string, unknown>> = [];
  const rpc = vi.fn(async (name: string, args?: Record<string, unknown>) => {
    if (name === "eva_clinic_financial_sync_claim_batch")
      return { data: { records: claimed }, error: null };
    completions.push(args ?? {});
    return { data: { status: args?.p_status }, error: null };
  });
  const opened: ClinicSuspensionReview[] = [];
  const resolved: string[] = [];
  const suspensionReviews = {
    open: vi.fn(async (review: ClinicSuspensionReview) => {
      opened.push(review);
    }),
    resolve: vi.fn(async (review: { syncId: string }) => {
      resolved.push(review.syncId);
    }),
  };
  const deps = {
    service: { rpc },
    fetcher: provider.fetcher,
    resolveConfig: async () => ({ base: "https://portal.mobimedical.com.br", token: "secret" }),
    suspensionReviews,
  };
  return { deps, completions, opened, resolved, provider };
}

describe("LSX suspension guard in the clinic financial sync worker", () => {
  it("surfaces a 403 on toggle-patient-status to C-Level and keeps the receipt UNKNOWN", async () => {
    const h = harness([overdue()], lsx({ forbidden: true }));
    const result = await processClinicFinancialSyncBatch(h.deps, { empresaId, productId });
    expect(result).toMatchObject({ claimed: 1, verified: 0, unknown: 1, suspensionReviewsOpen: 1 });
    expect(h.completions.map((args) => args.p_status)).toEqual(["UNKNOWN"]);
    expect(h.opened).toEqual([
      expect.objectContaining({
        syncId,
        clientId,
        providerPatientId: "77",
        financialStatus: "ATRASADO",
        issueCode: "lsx_suspension_forbidden",
        suspensionMode: "provider_toggle",
      }),
    ]);
    expect(JSON.stringify(h.opened)).not.toContain(cpf);
  });

  it("labels a refused reactivation of a paying patient separately", async () => {
    const h = harness(
      [
        overdue({
          financialStatus: "PAGANTE",
          providerPlanId: 204,
          coverageUntil: "2026-11-07T00:00:00.000Z",
        }),
      ],
      lsx({ forbidden: true, status: "INACTIVE" }),
    );
    await processClinicFinancialSyncBatch(h.deps, { empresaId, productId });
    expect(h.opened.map((review) => review.issueCode)).toEqual(["lsx_reactivation_forbidden"]);
  });

  it("never silently drops a needed review: no surface or a failed write fails the batch loudly", async () => {
    const h = harness([overdue()], lsx({ forbidden: true }));
    const { suspensionReviews: _omit, ...withoutSurface } = h.deps;
    await expect(
      processClinicFinancialSyncBatch(withoutSurface, { empresaId, productId }),
    ).rejects.toThrow("clinic_suspension_review_report_failed");
    // The UNKNOWN completion was still committed before failing.
    expect(h.completions.map((args) => args.p_status)).toEqual(["UNKNOWN"]);
    const failing = harness([overdue()], lsx({ forbidden: true }));
    failing.deps.suspensionReviews.open.mockRejectedValueOnce(new Error("db down"));
    await expect(
      processClinicFinancialSyncBatch(failing.deps, { empresaId, productId }),
    ).rejects.toThrow("clinic_suspension_review_report_failed");
  });

  it("manual review never calls toggle, still removes the plan, and opens a review", async () => {
    const h = harness([overdue()]);
    const result = await processClinicFinancialSyncBatch(h.deps, {
      empresaId,
      productId,
      suspension: "manual_review",
    });
    expect(h.provider.calls.some((call) => call.path.endsWith("toggle-patient-status/"))).toBe(
      false,
    );
    expect(h.provider.row).toMatchObject({ status: "ACTIVE", plan_id: 0, tags: [11] });
    expect(result).toMatchObject({ verified: 0, unknown: 1, suspensionReviewsOpen: 1 });
    expect(h.opened[0]).toMatchObject({
      issueCode: "lsx_suspension_manual_review",
      suspensionMode: "manual_review",
    });
  });

  it("manual review reconcile stays open while ACTIVE and resolves once a person inactivates", async () => {
    const provider = lsx();
    Object.assign(provider.row, { plan_id: 0, tags: [11] });
    const pending = harness([overdue({ status: "UNKNOWN" })], provider);
    const scope = { empresaId, productId, suspension: "manual_review" as const };
    await processClinicFinancialSyncBatch(pending.deps, scope);
    expect(pending.opened).toHaveLength(1);
    expect(provider.calls.every((call) => call.method === "GET")).toBe(true);
    provider.row.status = "INACTIVE";
    const fixed = harness([overdue({ status: "UNKNOWN" })], provider);
    const result = await processClinicFinancialSyncBatch(fixed.deps, scope);
    expect(result).toMatchObject({ verified: 1, suspensionReviewsOpen: 0 });
    expect(fixed.resolved).toEqual([syncId]);
  });

  it("manual review still reactivates a paying patient through the provider toggle", async () => {
    const h = harness(
      [
        overdue({
          financialStatus: "PAGANTE",
          providerPlanId: 204,
          coverageUntil: "2026-11-07T00:00:00.000Z",
        }),
      ],
      lsx({ status: "INACTIVE" }),
    );
    const result = await processClinicFinancialSyncBatch(h.deps, {
      empresaId,
      productId,
      suspension: "manual_review",
    });
    expect(result).toMatchObject({ verified: 1, suspensionReviewsOpen: 0 });
    expect(h.provider.row.status).toBe("ACTIVE");
  });

  it("rejects an unknown suspension mode before any claim", async () => {
    const h = harness([overdue()]);
    await expect(
      processClinicFinancialSyncBatch(h.deps, {
        empresaId,
        productId,
        suspension: "skip" as never,
      }),
    ).rejects.toThrow("clinic_financial_sync_scope_invalid");
    expect(h.deps.service.rpc).not.toHaveBeenCalled();
  });
});

describe("C-Level suspension review store", () => {
  function client() {
    const writes: Array<{ table: string; op: string; value: unknown; filters?: string[][] }> = [];
    let result: { error: unknown } = { error: null };
    const from = (table: string) => ({
      upsert: (value: unknown, options: unknown) => {
        writes.push({ table, op: "upsert", value: { value, options } });
        return Promise.resolve(result);
      },
      update: (value: unknown) => {
        const entry = { table, op: "update", value, filters: [] as string[][] };
        writes.push(entry);
        const chain: any = {
          eq: (column: string, v: string) => {
            entry.filters.push([column, v]);
            return chain;
          },
          then: (ok: (value: unknown) => unknown, ko?: (reason: unknown) => unknown) =>
            Promise.resolve(result).then(ok, ko),
        };
        return chain;
      },
    });
    return { client: { from }, writes, fail: () => (result = { error: new Error("x") }) };
  }
  const review: ClinicSuspensionReview = {
    empresaId,
    productId,
    syncId,
    clientId,
    providerPatientId: "77",
    financialStatus: "CANCELADO",
    financialVersion: version,
    issueCode: "lsx_suspension_forbidden",
    suspensionMode: "provider_toggle",
  };

  it("writes one idempotent OPEN data-quality issue without personal data", async () => {
    const c = client();
    await createClinicSuspensionReviewStore(c.client).open(review);
    expect(c.writes).toHaveLength(1);
    const { value, options } = c.writes[0].value as any;
    expect(c.writes[0].table).toBe("eva_data_quality_issues");
    expect(value).toMatchObject({
      empresa_id: empresaId,
      product_id: productId,
      entity_type: "clinic.financial_reconciliation",
      entity_id: syncId,
      issue_code: "lsx_suspension_forbidden",
      severity: "BLOCKING",
      status: "OPEN",
    });
    expect(value.evidence.action).toContain("painel LSX");
    expect(options).toEqual({
      onConflict: "empresa_id,entity_type,entity_id,issue_code,status",
      ignoreDuplicates: true,
    });
    expect(JSON.stringify(value)).not.toMatch(/52998224725|"(cpf|name|email|phone)"/i);
  });

  it("resolves only the OPEN item of that reconciliation and reports write errors", async () => {
    const c = client();
    const store = createClinicSuspensionReviewStore(
      c.client,
      () => new Date("2026-10-16T12:00:00Z"),
    );
    await store.resolve({ empresaId, syncId });
    expect(c.writes[0]).toMatchObject({
      op: "update",
      value: { status: "RESOLVED", resolved_at: "2026-10-16T12:00:00.000Z" },
      filters: [
        ["empresa_id", empresaId],
        ["entity_type", "clinic.financial_reconciliation"],
        ["entity_id", syncId],
        ["status", "OPEN"],
      ],
    });
    c.fail();
    await expect(store.open(review)).rejects.toThrow("clinic_suspension_review_open_failed");
  });

  it("parses EVA_CLINIC_SUSPENSION_MODE fail-closed", () => {
    expect(clinicSuspensionMode(undefined)).toBe("provider_toggle");
    expect(clinicSuspensionMode("manual_review")).toBe("manual_review");
    expect(() => clinicSuspensionMode("off")).toThrow("clinic_suspension_mode_invalid");
  });

  it("is wired into the scheduler-only inbox worker", async () => {
    const source = await readFile(
      resolve(process.cwd(), "supabase/functions/asaas-payment-inbox-worker/index.ts"),
      "utf8",
    );
    expect(source).toContain("suspensionReviews: createClinicSuspensionReviewStore(service)");
    expect(source).toContain(
      "readClinicFinancialSyncConfig((name) => Deno.env.get(name), CLINIC_SCOPE)",
    );
    expect(source).toContain("suspension: config.suspension");
  });
});
