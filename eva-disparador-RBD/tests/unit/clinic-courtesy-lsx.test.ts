import { readFileSync } from "node:fs";
import { describe, expect, it, vi } from "vitest";
import {
  applyCourtesyToLsx,
  type CourtesyLsxApi,
  type CourtesyLsxRecord,
  findLsxPatients,
  lsxExpiry,
  runClinicCourtesyLsxTick,
  runClinicCourtesyLsxTickSafely,
  sha256Hex,
} from "../../supabase/functions/_shared/clinic-courtesy-lsx";

const read = (path: string) => readFileSync(path, "utf8");
const CLIENT = "11111111-1111-4111-8111-111111111111";
const JOB = "22222222-2222-4222-8222-222222222222";
const LEASE = "33333333-3333-4333-8333-333333333333";
const CPF = "52998224725";

async function record(extra: Partial<CourtesyLsxRecord> = {}): Promise<CourtesyLsxRecord> {
  return {
    jobId: JOB,
    leaseId: LEASE,
    clientId: CLIENT,
    providerPatientId: 301,
    cpfSha256: await sha256Hex(CPF),
    active: true,
    providerPlanId: 203,
    coverageUntil: "2026-11-25T03:00:00Z",
    ...extra,
  };
}

const row = (extra: Record<string, unknown> = {}) => ({
  id: 301,
  cpf: "529.982.247-25",
  status: "INACTIVE",
  plan_id: 0,
  plan_expiry_date: null,
  is_holder: true,
  holder_cpf: null,
  extra_fields: {},
  ...extra,
});

function lsx(after: Record<string, unknown> | null) {
  const calls: Array<[string, unknown]> = [];
  const api: CourtesyLsxApi = {
    page: async (page) => {
      calls.push(["page", page]);
      return { count: 1, next: null, results: [row()] };
    },
    filterByCpf: async (cpf) => {
      calls.push(["filter", cpf]);
      return { count: after ? 1 : 0, next: null, results: after ? [after] : [] };
    },
    update: async (body) => {
      calls.push(["update", body]);
      return {};
    },
    toggle: async (body) => {
      calls.push(["toggle", body]);
      return {};
    },
  };
  return { api, calls };
}

describe("courtesy in LSX", () => {
  it("keeps the last covered day in São Paulo", () => {
    expect(lsxExpiry("2026-11-25T03:00:00Z")).toBe("2026-11-24");
  });

  it("activates an imported patient with the courtesy plan and verifies it", async () => {
    const { api, calls } = lsx(
      row({ status: "ACTIVE", plan_id: 203, plan_expiry_date: "2026-11-24" }),
    );
    expect(
      await applyCourtesyToLsx(api, await record(), row(), sha256Hex, "provider_toggle"),
    ).toEqual({ outcome: "VERIFIED", code: "updated" });
    expect(calls).toEqual([
      ["update", { cpf: CPF, plan_id: 203, plan_expiry_date: "2026-11-24" }],
      ["toggle", { cpf: CPF, active: true }],
      ["filter", CPF],
    ]);
  });

  it("inactivates without a plan, and leaves the toggle to a person in manual review", async () => {
    const active = row({ status: "ACTIVE", plan_id: 203, plan_expiry_date: "2026-11-24" });
    const off = await record({ active: false, providerPlanId: null, coverageUntil: null });
    const first = lsx(row({ status: "INACTIVE", plan_id: 0 }));
    expect(await applyCourtesyToLsx(first.api, off, active, sha256Hex, "provider_toggle")).toEqual({
      outcome: "VERIFIED",
      code: "updated",
    });
    expect(first.calls.slice(0, 2)).toEqual([
      ["update", { cpf: CPF, plan_id: 0 }],
      ["toggle", { cpf: CPF, active: false }],
    ]);
    const manual = lsx(null);
    expect(await applyCourtesyToLsx(manual.api, off, active, sha256Hex, "manual_review")).toEqual({
      outcome: "REVIEW",
      code: "lsx_suspension_manual_review",
    });
    expect(manual.calls.map(([name]) => name)).toEqual(["update"]);
  });

  it("does nothing when LSX already matches", async () => {
    const { api, calls } = lsx(null);
    const same = row({ status: "ACTIVE", plan_id: 203, plan_expiry_date: "2026-11-24" });
    expect(
      await applyCourtesyToLsx(api, await record(), same, sha256Hex, "provider_toggle"),
    ).toEqual({ outcome: "VERIFIED", code: "already_in_sync" });
    expect(calls).toEqual([]);
  });

  it("never touches another person, a dependent or a missing patient", async () => {
    const { api, calls } = lsx(null);
    const r = await record();
    expect(
      (
        await applyCourtesyToLsx(
          api,
          r,
          row({ cpf: "111.444.777-35" }),
          sha256Hex,
          "provider_toggle",
        )
      ).code,
    ).toBe("lsx_patient_identity_drift");
    expect(
      (
        await applyCourtesyToLsx(
          api,
          r,
          row({ extra_fields: { eva_client_id: "other" } }),
          sha256Hex,
          "provider_toggle",
        )
      ).code,
    ).toBe("lsx_patient_marked_other_client");
    expect(
      await applyCourtesyToLsx(api, r, row({ is_holder: false }), sha256Hex, "provider_toggle"),
    ).toEqual({ outcome: "REVIEW", code: "lsx_patient_dependent" });
    expect((await applyCourtesyToLsx(api, r, undefined, sha256Hex, "provider_toggle")).code).toBe(
      "lsx_patient_not_found",
    );
    expect(calls).toEqual([]);
  });

  it("classifies LSX failures", async () => {
    const failing = (status: number, where: "update" | "toggle"): CourtesyLsxApi => ({
      page: async () => ({ results: [] }),
      filterByCpf: async () => ({ results: [] }),
      update: async () => {
        if (where === "update") throw Object.assign(new Error("http"), { status });
      },
      toggle: async () => {
        throw Object.assign(new Error("http"), { status });
      },
    });
    const r = await record();
    expect(
      await applyCourtesyToLsx(failing(403, "toggle"), r, row(), sha256Hex, "provider_toggle"),
    ).toEqual({ outcome: "REVIEW", code: "lsx_status_toggle_forbidden" });
    expect(
      (await applyCourtesyToLsx(failing(422, "update"), r, row(), sha256Hex, "provider_toggle"))
        .code,
    ).toBe("lsx_update_rejected");
    expect(
      await applyCourtesyToLsx(failing(503, "update"), r, row(), sha256Hex, "provider_toggle"),
    ).toEqual({ outcome: "RETRY", code: "lsx_unavailable" });
  });

  it("pages filter-patients only until every wanted patient is found", async () => {
    const page = vi.fn(async (n: number) => ({
      next: n < 5 ? "next" : null,
      results: [{ id: n * 100 + 1, cpf: "x" }],
    }));
    const found = await findLsxPatients({ page } as unknown as CourtesyLsxApi, [201]);
    expect([...found.keys()]).toEqual([201]);
    expect(page).toHaveBeenCalledTimes(2);
  });

  it("claims, applies and finishes each record with codes only", async () => {
    const rpc = vi.fn(async (name: string) =>
      name === "eva_clinic_courtesy_lsx_claim"
        ? {
            data: {
              records: [
                {
                  jobId: JOB,
                  leaseId: LEASE,
                  clientId: CLIENT,
                  providerPatientId: "301",
                  cpfSha256: await sha256Hex(CPF),
                  active: true,
                  providerPlanId: 203,
                  coverageUntil: "2026-11-25T03:00:00Z",
                  version: "a".repeat(64),
                },
                { jobId: "bad" },
              ],
              skipped: 1,
              providerBaseUrl: "https://clinic.invalid",
            },
            error: null,
          }
        : { data: {}, error: null },
    );
    const { api } = lsx(row({ status: "ACTIVE", plan_id: 203, plan_expiry_date: "2026-11-24" }));
    const report = await runClinicCourtesyLsxTick(
      { service: { rpc }, lsxFor: () => api, sha256Hex },
      { empresaId: "e", productId: "p", suspension: "provider_toggle" },
    );
    expect(report).toMatchObject({
      claimed: 2,
      skippedAtClaim: 1,
      outcomes: { VERIFIED: 1, FAILED: 1 },
      codes: { updated: 1, courtesy_lsx_record_invalid: 1 },
    });
    expect(rpc).toHaveBeenCalledWith("eva_clinic_courtesy_lsx_finish", {
      p_job_id: JOB,
      p_lease_id: LEASE,
      p_outcome: "VERIFIED",
      p_code: "updated",
    });
    const broken = await runClinicCourtesyLsxTickSafely(
      {
        service: { rpc: async () => ({ data: null, error: { message: "x" } }) },
        lsxFor: () => api,
        sha256Hex,
      },
      { empresaId: "e", productId: "p", suspension: "provider_toggle" },
    );
    expect(broken.errorCode).toBe("courtesy_lsx_claim_failed");
  });

  it("the Edge requires the Diretoria and the financial sync gates, and logs no personal data", () => {
    const edge = read("supabase/functions/eva-clinic-courtesy-lsx-sync/index.ts");
    expect(edge).toContain("requireUser(request)");
    expect(edge).toContain('"eva_clinic_courtesy_list"');
    expect(edge).toContain("readClinicFinancialSyncConfig");
    expect(edge).not.toMatch(/console\.(log|error)\([^)]*cpf/i);
    expect(read("supabase/config.toml")).toMatch(
      /\[functions\.eva-clinic-courtesy-lsx-sync\]\nverify_jwt = true/,
    );
  });
});
