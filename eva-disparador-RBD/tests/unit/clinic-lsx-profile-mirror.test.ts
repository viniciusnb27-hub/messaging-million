import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  divergentFields,
  type LsxPatientApi,
  mirrorOne,
  type MirrorRecord,
  runClinicLsxProfileMirrorTick,
} from "../../supabase/functions/_shared/clinic-lsx-profile-mirror";

const read = (path: string) => readFileSync(path, "utf8");
const CLIENT = "11111111-1111-4111-8111-111111111111";
const OTHER = "22222222-2222-4222-8222-222222222222";
const JOB = "33333333-3333-4333-8333-333333333333";
const LEASE = "44444444-4444-4444-8444-444444444444";
const CPF = "11144477735";

function record(overrides: Partial<MirrorRecord> = {}): MirrorRecord {
  return {
    jobId: JOB,
    leaseId: LEASE,
    clientId: CLIENT,
    dryRun: false,
    cpf: CPF,
    profile: { name: "Paciente Sintético", email: "p@example.com", phone: "5541992345678" },
    ...overrides,
  };
}

class FakeHttpError extends Error {
  constructor(public status: number) {
    super(`failed (${status})`);
  }
}

function fakeLsx(rows: Array<Record<string, unknown>>, options: { ignoreUpdate?: boolean } = {}) {
  const updates: Array<Record<string, unknown>> = [];
  const lsx: LsxPatientApi = {
    async filterByCpf(cpf) {
      const results = rows.filter((row) => String(row.cpf).replace(/\D/g, "") === cpf);
      return { count: results.length, next: null, previous: null, results };
    },
    async update(body) {
      updates.push(body);
      if (options.ignoreUpdate) return {};
      const row = rows.find((item) => String(item.cpf).replace(/\D/g, "") === body.cpf);
      if (row) Object.assign(row, body);
      return {};
    },
  };
  return { lsx, updates };
}

const lsxRow = (overrides: Record<string, unknown> = {}) => ({
  id: 101,
  cpf: "111.444.777-35",
  name: "Paciente Sintético",
  email: "p@example.com",
  phone: "(41) 98888-7777",
  extra_fields: {},
  ...overrides,
});

describe("divergentFields", () => {
  it("ignores spacing, e-mail case and the country code", () => {
    expect(
      divergentFields(
        { name: " Paciente  Sintético ", email: "P@Example.com", phone: "41992345678" },
        { name: "Paciente Sintético", email: "p@example.com", phone: "5541992345678" },
      ),
    ).toEqual([]);
  });
  it("only compares fields the EVA has confirmed", () => {
    expect(
      divergentFields({ name: "Outro", email: "x@y.z", phone: "1" }, { phone: "5541992345678" }),
    ).toEqual(["phone"]);
  });
});

describe("mirrorOne", () => {
  it("sends only the CPF and the divergent fields, then verifies", async () => {
    const { lsx, updates } = fakeLsx([lsxRow()]);
    const result = await mirrorOne(lsx, record());
    expect(result).toEqual({
      outcome: "SUCCEEDED",
      code: "updated",
      providerPatientId: "101",
      fields: ["phone"],
    });
    expect(updates).toEqual([{ cpf: CPF, phone: "5541992345678" }]);
  });

  it("never touches a patient marked for another EVA client", async () => {
    const { lsx, updates } = fakeLsx([lsxRow({ extra_fields: { eva_client_id: OTHER } })]);
    expect((await mirrorOne(lsx, record())).code).toBe("lsx_patient_marked_other_client");
    expect(updates).toEqual([]);
  });

  it("accepts a patient already marked for this client", async () => {
    const { lsx, updates } = fakeLsx([lsxRow({ extra_fields: { eva_client_id: CLIENT } })]);
    expect((await mirrorOne(lsx, record())).outcome).toBe("SUCCEEDED");
    expect(updates).toHaveLength(1);
  });

  it("skips when the CPF is on more than one LSX patient or on none", async () => {
    const two = fakeLsx([lsxRow(), lsxRow({ id: 102 })]);
    expect(await mirrorOne(two.lsx, record())).toMatchObject({
      outcome: "SKIPPED",
      code: "lsx_patient_ambiguous",
    });
    expect(two.updates).toEqual([]);
    const none = fakeLsx([]);
    expect((await mirrorOne(none.lsx, record())).code).toBe("lsx_patient_not_found");
  });

  it("requires the exact LSX patient of a proved binding", async () => {
    const { lsx, updates } = fakeLsx([lsxRow()]);
    expect((await mirrorOne(lsx, record({ providerPatientId: "999" }))).code).toBe(
      "lsx_patient_binding_mismatch",
    );
    expect(updates).toEqual([]);
  });

  it("a dry run only lists the divergent fields", async () => {
    const { lsx, updates } = fakeLsx([lsxRow({ name: "Nome Antigo" })]);
    expect(await mirrorOne(lsx, record({ dryRun: true }))).toEqual({
      outcome: "SUCCEEDED",
      code: "dry_run_divergent",
      providerPatientId: "101",
      fields: ["name", "phone"],
    });
    expect(updates).toEqual([]);
  });

  it("does not write when LSX already matches", async () => {
    const { lsx, updates } = fakeLsx([lsxRow({ phone: "+55 41 99234-5678" })]);
    expect((await mirrorOne(lsx, record())).code).toBe("already_in_sync");
    expect(updates).toEqual([]);
  });

  it("retries when LSX does not keep the change", async () => {
    const { lsx } = fakeLsx([lsxRow()], { ignoreUpdate: true });
    expect(await mirrorOne(lsx, record())).toMatchObject({
      outcome: "RETRY",
      code: "lsx_update_unverified",
    });
  });

  it("classifies provider errors", async () => {
    const failing = (status: number, on: "read" | "write"): LsxPatientApi => ({
      async filterByCpf() {
        if (on === "read") throw new FakeHttpError(status);
        return { count: 1, next: null, previous: null, results: [lsxRow()] };
      },
      async update() {
        throw new FakeHttpError(status);
      },
    });
    expect((await mirrorOne(failing(503, "read"), record())).outcome).toBe("RETRY");
    expect((await mirrorOne(failing(429, "write"), record())).outcome).toBe("RETRY");
    expect(await mirrorOne(failing(400, "write"), record())).toMatchObject({
      outcome: "FAILED",
      code: "lsx_update_rejected",
    });
    expect((await mirrorOne(failing(401, "read"), record())).code).toBe("lsx_unauthorized");
    const network: LsxPatientApi = {
      async filterByCpf() {
        throw new TypeError("fetch failed");
      },
      async update() {
        return {};
      },
    };
    expect((await mirrorOne(network, record())).code).toBe("lsx_unavailable");
  });
});

describe("runClinicLsxProfileMirrorTick", () => {
  it("claims, mirrors and finishes each record with counters only", async () => {
    const calls: Array<[string, Record<string, unknown> | undefined]> = [];
    const { lsx } = fakeLsx([lsxRow()]);
    const report = await runClinicLsxProfileMirrorTick({
      service: {
        async rpc(name, args) {
          calls.push([name, args]);
          if (name === "eva_clinic_lsx_profile_mirror_claim")
            return {
              data: {
                enabled: true,
                providerBaseUrl: "https://portal.mobimedical.com.br",
                skipped: 1,
                records: [{ ...record(), profile: { phone: "5541992345678" } }],
              },
              error: null,
            };
          return { data: { status: "SUCCEEDED" }, error: null };
        },
      },
      lsxFor: () => lsx,
    });
    expect(report).toEqual({
      enabled: true,
      claimed: 1,
      skippedAtClaim: 1,
      outcomes: { SUCCEEDED: 1 },
      codes: { updated: 1 },
    });
    expect(calls[1]).toEqual([
      "eva_clinic_lsx_profile_mirror_finish",
      {
        p_job_id: JOB,
        p_lease_id: LEASE,
        p_outcome: "SUCCEEDED",
        p_code: "updated",
        p_provider_patient_id: "101",
        p_fields: ["phone"],
      },
    ]);
    expect(JSON.stringify(report)).not.toContain(CPF);
  });

  it("does nothing while the flag is off", async () => {
    let lsxBuilt = false;
    const report = await runClinicLsxProfileMirrorTick({
      service: { rpc: async () => ({ data: { enabled: false, records: [] }, error: null }) },
      lsxFor: () => {
        lsxBuilt = true;
        return fakeLsx([]).lsx;
      },
    });
    expect(report.enabled).toBe(false);
    expect(lsxBuilt).toBe(false);
  });

  it("an invalid base URL retries the records instead of calling LSX", async () => {
    const finishes: unknown[] = [];
    await runClinicLsxProfileMirrorTick({
      service: {
        async rpc(name, args) {
          if (name === "eva_clinic_lsx_profile_mirror_claim")
            return {
              data: { enabled: true, providerBaseUrl: "http://x", records: [record()] },
              error: null,
            };
          finishes.push(args);
          return { data: {}, error: null };
        },
      },
      lsxFor: () => {
        throw new Error("Private clinic credentials are required");
      },
    });
    expect(finishes).toEqual([
      expect.objectContaining({ p_outcome: "RETRY", p_code: "lsx_config_invalid" }),
    ]);
  });
});

describe("wiring", () => {
  it("the Edge writes to LSX only through update-patient and logs no personal data", () => {
    const sources = [
      read("supabase/functions/eva-clinic-lsx-profile-mirror-worker/index.ts"),
      read("supabase/functions/_shared/clinic-lsx-profile-mirror.ts"),
    ].join("\n");
    for (const endpoint of [
      "create-patient",
      "toggle-patient-status",
      "create-tag",
      "createPatient",
      "togglePatientStatus",
    ])
      expect(sources).not.toContain(endpoint);
    expect(sources).toContain("requireInternalOrServiceRoleRequest(request)");
    expect(sources).toContain('"PATCH"');
    expect(sources).not.toMatch(/console\.(log|error)\([^)]*(cpf|phone|email|record\.profile)/);
  });

  it("the scheduler job is off unless EVA_CLINIC_LSX_PROFILE_MIRROR_WORKER_ENABLED=true", () => {
    const scheduler = read("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain('env.EVA_CLINIC_LSX_PROFILE_MIRROR_WORKER_ENABLED === "true"');
    expect(scheduler).toContain('jobs.push("eva-clinic-lsx-profile-mirror-worker")');
  });

  it("the migration keeps the flag off and never changes the CPF in LSX", () => {
    const sql = read("supabase/migrations/20261025200000_eva_clinic_lsx_profile_mirror.sql");
    expect(sql).toContain("values('eva.clinic_lsx_phone_mirror',false)");
    const start = sql.indexOf("create table private.eva_clinic_lsx_profile_mirror_jobs");
    const table = sql.slice(start, sql.indexOf("\n);", start));
    // The outbox keeps no CPF, name, e-mail or phone: the worker reads them at claim time.
    expect(table).not.toMatch(/^\s*(cpf|name|email|phone)[a-z_]*\s/m);
  });
});
