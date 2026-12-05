import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  MOBIMEDICAL_LSX_IMPORT_SCOPE,
  normalizeLsxPatient,
  normalizeLsxPatientProfile,
  readClinicLsxImportConfig,
  readLsxPatientPage,
  runClinicLsxImportTick,
  type ClinicLsxImportConfig,
} from "../../supabase/functions/_shared/clinic-lsx-patient-import";

const base = "https://portal.mobimedical.com.br";
const runId = "6b1c7a52-4f3e-4f0a-9a43-2f1d1b9d6c11";
const authorization = JSON.stringify({ ...MOBIMEDICAL_LSX_IMPORT_SCOPE, enabled: true });

function env(values: Record<string, string>) {
  return (name: string) => values[name];
}

function lsxRow(id: number, overrides: Record<string, unknown> = {}) {
  return {
    id,
    name: `Paciente ${id}`,
    cpf: "111.444.777-35",
    phone: "(41) 99100-0002",
    email: "nao-vai@example.invalid",
    status: "ACTIVE",
    plan_id: 203,
    plan_expiry_date: "2026-12-31",
    is_holder: true,
    holder_cpf: null,
    birth_date: "1980-05-17",
    gender: "F",
    nationality: "Brasileira",
    address: { street: "Rua A", number: 10, city: "Curitiba", state: "PR", zip_code: "80.000-000" },
    tags: [1],
    extra_fields: { segredo: "x" },
    ...overrides,
  };
}

/** Fake LSX: pages of rows; records every request. */
function lsx(pages: unknown[][], status = 200) {
  const calls: Array<{ url: URL; method: string; auth: string | null }> = [];
  const fetcher: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input));
    calls.push({
      url,
      method: init.method ?? "GET",
      auth: new Headers(init.headers).get("authorization"),
    });
    const page = Number(url.searchParams.get("page"));
    const results = pages[page - 1] ?? [];
    const next =
      page < pages.length ? `${base}/api/clinic/filter-patients/?page=${page + 1}` : null;
    return new Response(
      JSON.stringify({ count: pages.flat().length, next, previous: null, results }),
      { status, headers: { "content-type": "application/json" } },
    );
  };
  return { fetcher, calls };
}

/** Fake service RPC: a minimal run state machine plus an optional courtesy RPC. */
function service(
  options: {
    courtesyMissing?: boolean;
    idle?: boolean;
    courtesyQueue?: number;
    profileError?: boolean;
    backfillIdle?: boolean;
  } = {},
) {
  const calls: Array<{ name: string; args: Record<string, any> }> = [];
  let nextPage = 1;
  let status = "RUNNING";
  const rpc = async (name: string, args: Record<string, any> = {}) => {
    calls.push({ name, args });
    if (name === "eva_clinic_lsx_import_run_start")
      return options.idle
        ? { data: { idle: true, mode: args.p_mode }, error: null }
        : {
            data: { runId, mode: args.p_mode, nextPage, providerBaseUrl: base, idle: false },
            error: null,
          };
    if (name === "eva_clinic_lsx_import_apply_page") {
      nextPage = args.p_next_page ?? nextPage;
      status = args.p_next_page === null ? "COMPLETED" : "RUNNING";
      return {
        data: {
          status,
          counters: { NEW: args.p_patients.length },
          providerCount: args.p_provider_count,
          missingCount: null,
        },
        error: null,
      };
    }
    if (name === "eva_clinic_lsx_import_profile_backfill_start")
      return options.backfillIdle
        ? { data: { idle: true, code: "lsx_profile_backfill_done" }, error: null }
        : {
            data: { runId, mode: "APPLY", nextPage, providerBaseUrl: base, idle: false },
            error: null,
          };
    if (name === "eva_clinic_lsx_import_profile_apply_page")
      return options.profileError
        ? { data: null, error: { message: "boom" } }
        : { data: { counters: { APPLIED: args.p_patients.length } }, error: null };
    if (name === "eva_clinic_lsx_import_run_fail")
      return { data: { status: "FAILED" }, error: null };
    if (name === "eva_clinic_lsx_import_courtesy_claim")
      return {
        data: {
          records: Array.from({ length: options.courtesyQueue ?? 2 }, (_, i) => ({
            receiptId: `00000000-0000-4000-8000-00000000000${i + 1}`,
            clientId: `10000000-0000-4000-8000-00000000000${i + 1}`,
          })),
        },
        error: null,
      };
    if (name === "eva_clinic_courtesy_grant")
      return options.courtesyMissing
        ? { data: null, error: { code: "PGRST202", message: "function not found" } }
        : { data: { ok: true }, error: null };
    if (name === "eva_clinic_lsx_import_courtesy_mark") return { data: { ok: true }, error: null };
    return { data: null, error: { message: "unexpected" } };
  };
  return { rpc, calls };
}

const enabled = (overrides: Partial<Extract<ClinicLsxImportConfig, { enabled: true }>> = {}) =>
  ({
    enabled: true,
    error: null,
    mode: "DRY_RUN",
    courtesy: false,
    pagesPerTick: 4,
    refreshMinutes: 360,
    ...overrides,
  }) as ClinicLsxImportConfig;

describe("readClinicLsxImportConfig", () => {
  it("is off by default", () => {
    expect(readClinicLsxImportConfig(env({}))).toEqual({ enabled: false, error: null });
  });

  it("defaults to dry run and keeps the courtesy off outside apply", () => {
    const config = readClinicLsxImportConfig(
      env({
        EVA_CLINIC_LSX_IMPORT_ENABLED: "true",
        EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: authorization,
        EVA_CLINIC_LSX_IMPORT_COURTESY_ENABLED: "true",
      }),
    );
    expect(config).toMatchObject({ enabled: true, mode: "DRY_RUN", courtesy: false });
  });

  it("enables apply and courtesy only when both are explicit", () => {
    const config = readClinicLsxImportConfig(
      env({
        EVA_CLINIC_LSX_IMPORT_ENABLED: "true",
        EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: authorization,
        EVA_CLINIC_LSX_IMPORT_MODE: "apply",
        EVA_CLINIC_LSX_IMPORT_COURTESY_ENABLED: "true",
      }),
    );
    expect(config).toMatchObject({ enabled: true, mode: "APPLY", courtesy: true });
  });

  it.each([
    [{ EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: "{" }, "clinic_lsx_import_authorization_invalid"],
    [
      {
        EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: JSON.stringify({
          ...MOBIMEDICAL_LSX_IMPORT_SCOPE,
          empresaId: "00000000-0000-4000-8000-000000000000",
          enabled: true,
        }),
      },
      "clinic_lsx_import_authorization_invalid",
    ],
    [
      { EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: authorization, EVA_CLINIC_LSX_IMPORT_MODE: "yes" },
      "clinic_lsx_import_mode_invalid",
    ],
    [
      {
        EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: authorization,
        EVA_CLINIC_LSX_IMPORT_PAGES_PER_TICK: "99",
      },
      "clinic_lsx_import_pages_invalid",
    ],
    [
      {
        EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: authorization,
        EVA_CLINIC_LSX_IMPORT_REFRESH_MINUTES: "5",
      },
      "clinic_lsx_import_refresh_invalid",
    ],
  ])("fails closed on %j", (values, error) => {
    expect(
      readClinicLsxImportConfig(env({ EVA_CLINIC_LSX_IMPORT_ENABLED: "true", ...values })),
    ).toEqual({ enabled: false, error });
  });
});

describe("normalizeLsxPatient", () => {
  it("keeps only what the import needs (no e-mail, tags or extra fields)", () => {
    expect(normalizeLsxPatient(lsxRow(7))).toEqual({
      providerPatientId: "7",
      cpf: "11144477735",
      name: "Paciente 7",
      phone: "41991000002",
      providerStatus: "ACTIVE",
      planId: "203",
      planExpiry: "2026-12-31",
      isHolder: true,
    });
  });

  it("marks a row with holder_cpf as a dependent and drops unreadable rows", () => {
    expect(normalizeLsxPatient(lsxRow(8, { holder_cpf: "529.982.247-25" }))?.isHolder).toBe(false);
    expect(normalizeLsxPatient({ id: 0, name: "x" })).toBeNull();
    expect(normalizeLsxPatient({ id: 9, name: "" })).toBeNull();
    expect(normalizeLsxPatient(null)).toBeNull();
  });
});

describe("normalizeLsxPatientProfile", () => {
  it("reads e-mail, birth date, sex, nationality and address from the LSX row", () => {
    expect(normalizeLsxPatientProfile(lsxRow(7))).toEqual({
      providerPatientId: "7",
      cpf: "11144477735",
      phone: "41991000002",
      profile: {
        email: "nao-vai@example.invalid",
        birthDate: "1980-05-17",
        gender: "F",
        nationality: "Brasileira",
        address: {
          street: "Rua A",
          number: "10",
          city: "Curitiba",
          state: "PR",
          zipCode: "80000000",
        },
      },
    });
  });

  it("drops impossible dates, bad e-mails and unknown sex; keeps flat address columns", () => {
    const row = lsxRow(8, {
      email: "sem-arroba",
      birth_date: "2999-01-01",
      gender: "??",
      nationality: "",
      address: null,
      logradouro: "Rua B",
      cep: "01310-100",
    });
    expect(normalizeLsxPatientProfile(row)?.profile).toEqual({
      email: null,
      birthDate: null,
      gender: null,
      nationality: null,
      address: { street: "Rua B", zipCode: "01310100" },
    });
    expect(
      normalizeLsxPatientProfile(lsxRow(9, { birth_date: "2020-02-31" }))?.profile.birthDate,
    ).toBeNull();
    expect(normalizeLsxPatientProfile(lsxRow(10, { gender: "Masculino" }))?.profile.gender).toBe(
      "M",
    );
    expect(normalizeLsxPatientProfile({ id: 0, name: "x" })).toBeNull();
  });

  it("never lets address keys outside the whitelist through", () => {
    const profile = normalizeLsxPatientProfile(
      lsxRow(11, { address: { street: "Rua C", segredo: "x", cpf: "11144477735" } }),
    )?.profile;
    expect(profile?.address).toEqual({ street: "Rua C" });
  });
});

describe("readLsxPatientPage", () => {
  it("only issues a GET to filter-patients with the server token", async () => {
    const provider = lsx([[lsxRow(1)]]);
    const page = await readLsxPatientPage(provider.fetcher, base, "token", 1);
    expect(page).toMatchObject({ count: 1, hasNext: false, invalidRows: 0 });
    expect(provider.calls).toHaveLength(1);
    expect(provider.calls[0].method).toBe("GET");
    expect(provider.calls[0].url.pathname).toBe("/api/clinic/filter-patients/");
    expect(provider.calls[0].url.searchParams.get("page_size")).toBe("50");
    expect(provider.calls[0].auth).toBe("Bearer token");
  });

  it("refuses an unapproved base and a foreign next link", async () => {
    await expect(
      readLsxPatientPage(lsx([[]]).fetcher, "https://evil.example", "t", 1),
    ).rejects.toThrow("clinic_provider_origin_invalid");
    const foreign: typeof fetch = async () =>
      new Response(
        JSON.stringify({
          count: 1,
          next: "https://evil.example/next",
          previous: null,
          results: [],
        }),
        { status: 200 },
      );
    await expect(readLsxPatientPage(foreign, base, "t", 1)).rejects.toThrow(
      "clinic_provider_shape_unsupported",
    );
  });

  it("treats an LSX error as unavailable", async () => {
    await expect(readLsxPatientPage(lsx([[]], 503).fetcher, base, "t", 1)).rejects.toThrow(
      "clinic_provider_unavailable",
    );
  });
});

describe("runClinicLsxImportTick", () => {
  it("does nothing while disabled", async () => {
    const db = service();
    const provider = lsx([[lsxRow(1)]]);
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: provider.fetcher, resolveToken: () => "t" },
      { enabled: false, error: null },
    );
    expect(report).toEqual({ enabled: false, externalEffects: false });
    expect(db.calls).toHaveLength(0);
    expect(provider.calls).toHaveLength(0);
  });

  it("reads every page in order and completes the dry run without courtesy", async () => {
    const db = service();
    const provider = lsx([[lsxRow(1), lsxRow(2)], [lsxRow(3)]]);
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: provider.fetcher, resolveToken: () => "t" },
      enabled(),
    );
    expect(report).toMatchObject({
      runId,
      runStatus: "COMPLETED",
      pagesThisTick: 2,
      providerCount: 3,
    });
    const pages = db.calls.filter((call) => call.name === "eva_clinic_lsx_import_apply_page");
    expect(pages.map((call) => [call.args.p_page, call.args.p_next_page])).toEqual([
      [1, 2],
      [2, null],
    ]);
    expect(JSON.stringify(pages[0].args.p_patients)).not.toContain("example.invalid");
    // Profile data only goes to the profile RPC, and only on apply.
    expect(db.calls.some((call) => call.name === "eva_clinic_lsx_import_profile_apply_page")).toBe(
      false,
    );
    expect(provider.calls.every((call) => call.method === "GET")).toBe(true);
    expect(db.calls.some((call) => call.name === "eva_clinic_courtesy_grant")).toBe(false);
  });

  it("stops at the per-tick page budget and resumes later", async () => {
    const db = service();
    const provider = lsx([[lsxRow(1)], [lsxRow(2)], [lsxRow(3)]]);
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: provider.fetcher, resolveToken: () => "t" },
      enabled({ pagesPerTick: 2 }),
    );
    expect(report).toMatchObject({ runStatus: "RUNNING", pagesThisTick: 2 });
  });

  it("is idle when a recent run completed", async () => {
    const db = service({ idle: true });
    const provider = lsx([[lsxRow(1)]]);
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: provider.fetcher, resolveToken: () => "t" },
      enabled(),
    );
    expect(report.idle).toBe(true);
    expect(provider.calls).toHaveLength(0);
  });

  it("keeps the run open on a transient LSX failure", async () => {
    const db = service();
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)]], 503).fetcher, resolveToken: () => "t" },
      enabled(),
    );
    expect(report.errorCode).toBe("clinic_provider_unavailable");
    expect(db.calls.some((call) => call.name === "eva_clinic_lsx_import_run_fail")).toBe(false);
  });

  it("grants the 30-day courtesy on apply and records it", async () => {
    const db = service();
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)]]).fetcher, resolveToken: () => "t" },
      enabled({ mode: "APPLY", courtesy: true }),
    );
    expect(report.courtesy).toEqual({
      granted: 2,
      failed: 0,
      pendingDependency: false,
      enabled: true,
    });
    const grant = db.calls.find((call) => call.name === "eva_clinic_courtesy_grant")!;
    expect(grant.args).toMatchObject({ p_days: 30 });
    expect(grant.args.p_reason).toMatch(/^lsx_import:/);
  });

  it("reports the missing Frente B courtesy RPC as a dependency and stops calling it", async () => {
    const db = service({ courtesyMissing: true, courtesyQueue: 3 });
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)]]).fetcher, resolveToken: () => "t" },
      enabled({ mode: "APPLY", courtesy: true }),
    );
    expect(report.courtesy).toMatchObject({ failed: 1, pendingDependency: true });
    expect(db.calls.filter((call) => call.name === "eva_clinic_courtesy_grant")).toHaveLength(1);
    expect(
      db.calls.find((call) => call.name === "eva_clinic_lsx_import_courtesy_mark")!.args,
    ).toMatchObject({ p_granted: false, p_code: "courtesy_rpc_missing" });
  });
});

describe("profile import", () => {
  const apply = (overrides = {}) => enabled({ mode: "APPLY", ...overrides });

  it("sends phone, e-mail and registration data to the profile RPC after each applied page", async () => {
    const db = service();
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)], [lsxRow(2)]]).fetcher, resolveToken: () => "t" },
      apply(),
    );
    const names = db.calls.map((call) => call.name);
    expect(names.indexOf("eva_clinic_lsx_import_profile_apply_page")).toBeGreaterThan(
      names.indexOf("eva_clinic_lsx_import_apply_page"),
    );
    const profile = db.calls.filter(
      (call) => call.name === "eva_clinic_lsx_import_profile_apply_page",
    );
    expect(profile).toHaveLength(2);
    expect(profile[0].args.p_patients[0]).toMatchObject({
      providerPatientId: "1",
      phone: "41991000002",
      profile: { email: "nao-vai@example.invalid", birthDate: "1980-05-17" },
    });
    expect(report.profile).toEqual({ counters: { APPLIED: 1 } });
    // The import snapshot call stays free of the profile, and the report never carries it.
    const pages = db.calls.filter((call) => call.name === "eva_clinic_lsx_import_apply_page");
    expect(JSON.stringify(pages[0].args.p_patients)).not.toContain("example.invalid");
    expect(JSON.stringify(report)).not.toContain("example.invalid");
  });

  it("is data only: GET on LSX, no courtesy, message, portal or PIN call", async () => {
    const db = service();
    const provider = lsx([[lsxRow(1)]]);
    await runClinicLsxImportTick(
      { service: db, fetcher: provider.fetcher, resolveToken: () => "t" },
      apply(),
    );
    expect(provider.calls.every((call) => call.method === "GET")).toBe(true);
    expect(db.calls.some((call) => /courtesy|message|send|portal|pin/i.test(call.name))).toBe(
      false,
    );
  });

  it("a profile failure is reported without losing the applied page", async () => {
    const db = service({ profileError: true });
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)], [lsxRow(2)]]).fetcher, resolveToken: () => "t" },
      apply(),
    );
    expect(report.errorCode).toBe("clinic_lsx_import_profile_failed");
    expect(report.pagesThisTick).toBe(1);
    expect(db.calls.some((call) => call.name === "eva_clinic_lsx_import_run_fail")).toBe(false);
  });

  it("a reprocessing key opens its own run and a failure closes it so the key can retry", async () => {
    const db = service({ profileError: true });
    const report = await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)], [lsxRow(2)]]).fetcher, resolveToken: () => "t" },
      apply({ profileBackfillKey: "perfil-v1" }),
    );
    const start = db.calls.find(
      (call) => call.name === "eva_clinic_lsx_import_profile_backfill_start",
    )!;
    expect(start.args).toMatchObject({ p_key: "perfil-v1" });
    expect(db.calls.some((call) => call.name === "eva_clinic_lsx_import_run_start")).toBe(false);
    expect(
      db.calls.find((call) => call.name === "eva_clinic_lsx_import_run_fail")?.args,
    ).toMatchObject({ p_error_code: "clinic_lsx_import_profile_failed" });
    expect(report.runStatus).toBe("FAILED");
  });

  it("falls back to the regular refresh once the key already ran", async () => {
    const db = service({ backfillIdle: true });
    await runClinicLsxImportTick(
      { service: db, fetcher: lsx([[lsxRow(1)]]).fetcher, resolveToken: () => "t" },
      apply({ profileBackfillKey: "perfil-v1" }),
    );
    expect(db.calls.map((call) => call.name).slice(0, 2)).toEqual([
      "eva_clinic_lsx_import_profile_backfill_start",
      "eva_clinic_lsx_import_run_start",
    ]);
  });

  it("reads the key only in apply and fails closed on a malformed one", () => {
    const values = {
      EVA_CLINIC_LSX_IMPORT_ENABLED: "true",
      EVA_CLINIC_LSX_IMPORT_AUTHORIZATION: authorization,
      EVA_CLINIC_LSX_IMPORT_PROFILE_BACKFILL_KEY: "perfil-v1",
    };
    expect(
      readClinicLsxImportConfig(env({ ...values, EVA_CLINIC_LSX_IMPORT_MODE: "apply" })),
    ).toMatchObject({ enabled: true, profileBackfillKey: "perfil-v1" });
    expect(readClinicLsxImportConfig(env(values))).toMatchObject({
      enabled: true,
      mode: "DRY_RUN",
      profileBackfillKey: null,
    });
    expect(
      readClinicLsxImportConfig(
        env({ ...values, EVA_CLINIC_LSX_IMPORT_PROFILE_BACKFILL_KEY: "Chave Ruim!" }),
      ),
    ).toEqual({ enabled: false, error: "clinic_lsx_import_profile_key_invalid" });
  });
});

describe("worker and scheduler wiring", () => {
  const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

  it("the worker never calls an LSX write endpoint", () => {
    const sources = [
      read("supabase/functions/eva-clinic-lsx-patient-import-worker/index.ts"),
      read("supabase/functions/_shared/clinic-lsx-patient-import.ts"),
    ].join("\n");
    for (const endpoint of [
      "create-patient",
      "update-patient",
      "toggle-patient-status",
      "create-tag",
    ])
      expect(sources).not.toContain(endpoint);
    expect(sources).toContain("requireInternalOrServiceRoleRequest(request)");
  });

  it("the scheduler job is off unless EVA_CLINIC_LSX_IMPORT_WORKER_ENABLED=true", () => {
    const scheduler = read("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain('env.EVA_CLINIC_LSX_IMPORT_WORKER_ENABLED === "true"');
    expect(scheduler).toContain('jobs.push("eva-clinic-lsx-patient-import-worker")');
  });
});
