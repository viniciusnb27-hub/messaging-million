import { describe, expect, it } from "vitest";
import {
  syncClinicFinancialPlan,
  type ClinicFinancialPlanInput,
} from "../../supabase/functions/_shared/clinic-financial-plan-sync";

const cpf = "52998224725";
const holderCpf = "11144477735";
const clientId = "4d5ecb8c-1e97-4ee6-9fa0-23a6a4a32e53";
const trialId = "1ea9193f-f93b-44c9-8d02-fcef12c9d00a";
const provisioningId = "2ba04214-bd58-4ea8-a2d8-867b34a3e251";
const version = "a".repeat(64);
const config = { base: "https://portal.mobimedical.com.br", token: "test-token" };
const activeExpiry = "2026-11-06";

function paid(overrides: Partial<ClinicFinancialPlanInput> = {}): ClinicFinancialPlanInput {
  return {
    clientId,
    cpf,
    name: "Paciente Teste",
    financialStatus: "PAGANTE",
    providerPlanId: 204,
    coverageUntil: "2026-11-07T00:00:00.000Z",
    version,
    allowCreate: false,
    ...overrides,
  };
}

function patient(overrides: Record<string, unknown> = {}) {
  return {
    id: 77,
    cpf,
    name: "Paciente Teste",
    status: "ACTIVE",
    is_holder: true,
    holder_cpf: null,
    plan_id: 207,
    plan_expiry_date: activeExpiry,
    tags: [50, 10],
    extra_fields: { eva_trial_id: trialId },
    ...overrides,
  };
}

function provider(
  initialRows: Record<string, unknown>[],
  initialTags = [
    { id: 10, name: "PAGANTE" },
    { id: 11, name: "ATRASADO" },
    { id: 12, name: "CANCELADO" },
    { id: 13, name: "Degustação" },
  ],
) {
  const rows = [...initialRows];
  const calls: Array<{ url: URL; method: string; body?: any }> = [];
  const fetcher: typeof fetch = async (input, init = {}) => {
    const url = new URL(String(input));
    const method = init.method ?? "GET";
    const body = init.body ? JSON.parse(String(init.body)) : undefined;
    calls.push({ url, method, body });
    const json = (value: unknown, status = 200) =>
      new Response(JSON.stringify(value), {
        status,
        headers: { "content-type": "application/json" },
      });
    if (url.pathname.endsWith("filter-patients/")) {
      const markerFilters = [...url.searchParams.entries()].filter(([key]) =>
        key.startsWith("extra_fields__"),
      );
      const filtered =
        markerFilters.length > 0
          ? rows.filter((row: any) =>
              markerFilters.every(
                ([key, value]) => row.extra_fields?.[key.slice("extra_fields__".length)] === value,
              ),
            )
          : rows.filter((row: any) =>
              row.cpf.replace(/[.\-\s]/g, "").includes(url.searchParams.get("cpf")!),
            );
      return json({ count: filtered.length, next: null, previous: null, results: filtered });
    }
    if (url.pathname.endsWith("patient-tags/"))
      return json({ count: initialTags.length, next: null, previous: null, results: initialTags });
    if (url.pathname.endsWith("create-tag/")) {
      const tag = { id: 20 + initialTags.length, name: body.name };
      initialTags.push(tag);
      return json(tag, 201);
    }
    if (url.pathname.endsWith("create-patient/")) {
      rows.push({
        id: 88,
        cpf: body.cpf,
        name: body.name,
        status: "ACTIVE",
        is_holder: !body.holder_cpf,
        holder_cpf: body.holder_cpf ?? null,
        plan_id: body.plan_id,
        plan_expiry_date: body.plan_expiry_date,
        tags: body.tags,
        extra_fields: body.extra_fields,
      });
      return json({ id: 88 }, 201);
    }
    if (url.pathname.endsWith("update-patient/")) {
      const row = rows.find((item: any) => item.cpf.replace(/[.\-\s]/g, "") === body.cpf)! as any;
      Object.assign(row, body);
      if (Object.hasOwn(body, "holder_cpf")) {
        row.is_holder = body.holder_cpf == null;
        row.holder_cpf = body.holder_cpf;
      }
      return json({ ok: true });
    }
    if (url.pathname.endsWith("toggle-patient-status/")) {
      const row = rows.find((item: any) => item.cpf.replace(/[.\-\s]/g, "") === body.cpf)! as any;
      row.status = body.active ? "ACTIVE" : "INACTIVE";
      return json({ ok: true });
    }
    return json({}, 404);
  };
  return { fetcher, calls, rows };
}

describe("syncClinicFinancialPlan", () => {
  it("upgrades a paid trial patient from plan 207, preserving unmanaged tags", async () => {
    const mock = provider(
      [patient({ tags: [50, 13] })],
      [
        { id: 10, name: "Pagante" },
        { id: 11, name: "Atrasado" },
        { id: 12, name: "Cancelado" },
        { id: 13, name: "Degustação" },
      ],
    );
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({
        trialId,
        providerPatientId: 77,
        coverageUntil: "2026-11-07T00:00:00Z",
      }),
      "provision",
    );
    expect(mock.rows[0].plan_id).toBe(204);
    expect(mock.rows[0].plan_expiry_date).toBe("2026-11-06");
    expect(mock.rows[0].tags).toEqual([50, 10]);
    expect(result).toMatchObject({ patientId: 77, tagId: 10 });
    expect(result.receiptHash).toMatch(/^[0-9a-f]{64}$/);
  });

  it("uses the São Paulo calendar day for coverage that ends at São Paulo midnight", async () => {
    // 20261019230100: monthly coverage ends at 00:00 America/Sao_Paulo (03:00Z).
    // The last covered day is the 6th; the UTC date of 02:59Z would be the 7th.
    const mock = provider(
      [patient({ plan_id: 207, tags: [50, 13] })],
      [
        { id: 10, name: "Pagante" },
        { id: 11, name: "Atrasado" },
        { id: 12, name: "Cancelado" },
        { id: 13, name: "Degustação" },
      ],
    );
    await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ trialId, providerPatientId: 77, coverageUntil: "2026-11-07T03:00:00Z" }),
      "provision",
    );
    expect(mock.rows[0].plan_expiry_date).toBe("2026-11-06");
  });

  it("resolves canonical title-case managed labels instead of creating uppercase duplicates", async () => {
    const mock = provider(
      [patient({ plan_id: 207, tags: [50, 13] })],
      [
        { id: 10, name: "Pagante" },
        { id: 11, name: "Atrasado" },
        { id: 12, name: "Cancelado" },
        { id: 13, name: "Degustação" },
      ],
    );
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({
        trialId,
        providerPatientId: 77,
        coverageUntil: "2026-11-07T00:00:00.000Z",
      }),
      "provision",
    );
    expect(result.tagId).toBe(10);
    expect(mock.rows[0].tags).toEqual([50, 10]);
    expect(mock.calls.some((call) => call.url.pathname.endsWith("create-tag/"))).toBe(false);
  });

  it("fails closed on duplicate case or accent aliases for a managed label", async () => {
    const mock = provider(
      [patient()],
      [
        { id: 10, name: "Pagante" },
        { id: 14, name: "PAGANTE" },
        { id: 11, name: "Atrasado" },
        { id: 12, name: "Cancelado" },
        { id: 13, name: "Degustação" },
      ],
    );
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({
          trialId,
          providerPatientId: 77,
        }),
        "provision",
      ),
    ).rejects.toThrow("clinic_managed_tag_ambiguous");
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
  });

  it("adopts an LSX patient created outside EVA on a paid provision", async () => {
    const mock = provider([patient({ extra_fields: { origem: "painel" }, phone: "41996442992" })]);
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ allowCreate: true, provisioningId, phone: "5541996442992" }),
      "provision",
    );
    expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
    const stamp = mock.calls.find(
      (call) => call.method === "PATCH" && call.body?.extra_fields?.eva_client_id,
    )!;
    expect(stamp.body.extra_fields).toEqual({
      origem: "painel",
      eva_client_id: clientId,
      eva_financial_sync_id: provisioningId,
    });
    expect(result.patientId).toBe(77);
    expect(mock.rows[0]).toMatchObject({ plan_id: 204, status: "ACTIVE" });
  });

  it("adopts without a phone on file and fills the verified phone", async () => {
    const mock = provider([patient({ extra_fields: {} })]);
    await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ allowCreate: true, provisioningId, phone: "5541996442992" }),
      "provision",
    );
    const stamp = mock.calls.find((call) => call.body?.extra_fields?.eva_client_id)!;
    expect(stamp.body.phone).toBe("5541996442992");
  });

  it.each([
    [
      "a different phone on file",
      { phone: "11988887777" },
      {},
      "clinic_patient_adopt_phone_mismatch",
    ],
    [
      "a provision not allowed to create",
      {},
      { allowCreate: false },
      "clinic_patient_unbound_denied",
    ],
    ["a reconcile", {}, { mode: "reconcile" }, "clinic_patient_missing"],
  ])("does not adopt with %s", async (_label, rowOverrides, inputOverrides, error) => {
    const mock = provider([patient({ extra_fields: {}, ...rowOverrides })]);
    const { mode, ...input } = inputOverrides as Record<string, unknown>;
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({ allowCreate: true, provisioningId, phone: "5541996442992", ...input }),
        (mode as "provision" | "reconcile") ?? "provision",
      ),
    ).rejects.toThrow(error);
    expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
    expect(mock.calls.some((call) => call.body?.extra_fields?.eva_client_id)).toBe(false);
  });

  describe("LSX-imported binding (20261024270300)", () => {
    const imported = (overrides: Partial<ClinicFinancialPlanInput> = {}) =>
      paid({
        allowCreate: false,
        importedBinding: true,
        providerPatientId: 77,
        provisioningId,
        phone: "5541996442992",
        ...overrides,
      });

    it("stamps the EVA markers on the imported LSX patient on the paid click", async () => {
      const mock = provider([
        patient({ extra_fields: { origem: "painel" }, phone: "41996442992" }),
      ]);
      const result = await syncClinicFinancialPlan(mock.fetcher, config, imported(), "provision");
      expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
      const stamp = mock.calls.find((call) => call.body?.extra_fields?.eva_client_id)!;
      expect(stamp.body.extra_fields).toEqual({
        origem: "painel",
        eva_client_id: clientId,
        eva_financial_sync_id: provisioningId,
      });
      expect(result.patientId).toBe(77);
      expect(mock.rows[0]).toMatchObject({ plan_id: 204, status: "ACTIVE" });
    });

    it.each([
      ["another LSX patient id", {}, { providerPatientId: 78 }, "clinic_patient_identity_drift"],
      [
        "a marker of another EVA client",
        { extra_fields: { eva_client_id: "0f0f0f0f-0f0f-4f0f-8f0f-0f0f0f0f0f0f" } },
        {},
        "clinic_patient_identity_drift",
      ],
      [
        "a different phone on file",
        { phone: "11988887777" },
        {},
        "clinic_patient_adopt_phone_mismatch",
      ],
      [
        "create permission at the same time",
        {},
        { allowCreate: true },
        "clinic_financial_plan_input_invalid",
      ],
      ["no sync lease", {}, { provisioningId: undefined }, "clinic_financial_plan_input_invalid"],
    ])("never takes over with %s", async (_label, rowOverrides, inputOverrides, error) => {
      const mock = provider([patient({ extra_fields: {}, ...rowOverrides })]);
      await expect(
        syncClinicFinancialPlan(mock.fetcher, config, imported(inputOverrides), "provision"),
      ).rejects.toThrow(error);
      expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
      expect(mock.calls.some((call) => call.body?.extra_fields?.eva_client_id)).toBe(false);
    });

    it("never creates a patient when LSX no longer has it", async () => {
      const mock = provider([]);
      await expect(
        syncClinicFinancialPlan(mock.fetcher, config, imported(), "provision"),
      ).rejects.toThrow("clinic_financial_patient_creation_denied");
      expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
    });
  });

  it("creates a dependent paid account with its holder CPF and client marker", async () => {
    const mock = provider([]);
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ allowCreate: true, holderCpf, provisioningId }),
      "provision",
    );
    const create = mock.calls.find((call) => call.url.pathname.endsWith("create-patient/"))!;
    expect(create.body).toMatchObject({
      holder_cpf: holderCpf,
      extra_fields: { eva_client_id: clientId, eva_financial_sync_id: provisioningId },
      no_email: true,
    });
    expect(result.patientId).toBe(88);
  });

  it.each([400, 409, 422])(
    "names an LSX refusal (%s) of a dependent creation, e.g. Familiar plan 206 at its limit",
    async (status) => {
      const mock = provider([]);
      const fetcher: typeof fetch = async (input, init) =>
        new URL(String(input)).pathname.endsWith("create-patient/")
          ? new Response(JSON.stringify({ detail: "limit" }), { status })
          : mock.fetcher(input, init);
      await expect(
        syncClinicFinancialPlan(
          fetcher,
          config,
          paid({ allowCreate: true, holderCpf, provisioningId, providerPlanId: 206 }),
          "provision",
        ),
      ).rejects.toThrow("clinic_provider_rejected");
    },
  );
  it("keeps a provider outage on creation as unavailable", async () => {
    const mock = provider([]);
    const fetcher: typeof fetch = async (input, init) =>
      new URL(String(input)).pathname.endsWith("create-patient/")
        ? new Response("{}", { status: 503 })
        : mock.fetcher(input, init);
    await expect(
      syncClinicFinancialPlan(
        fetcher,
        config,
        paid({ allowCreate: true, holderCpf, provisioningId }),
        "provision",
      ),
    ).rejects.toThrow("clinic_provider_unavailable");
  });
  it("recovers a possibly-created patient by the exact current lease using GET only", async () => {
    const recovered = patient({
      id: 88,
      plan_id: 204,
      plan_expiry_date: activeExpiry,
      tags: [10],
      extra_fields: { eva_client_id: clientId, eva_financial_sync_id: provisioningId },
    });
    const mock = provider([recovered]);
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ allowCreate: true, provisioningId }),
      "reconcile",
    );
    expect(result.patientId).toBe(88);
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
    expect(
      mock.calls.some(
        (call) =>
          call.url.searchParams.get("extra_fields__eva_client_id") === clientId &&
          call.url.searchParams.get("extra_fields__eva_financial_sync_id") === provisioningId,
      ),
    ).toBe(true);
  });

  it("does not adopt a CPF row with only an older client marker", async () => {
    const oldLease = patient({ id: 88, extra_fields: { eva_client_id: clientId } });
    const mock = provider([oldLease]);
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({ allowCreate: true, provisioningId }),
        "reconcile",
      ),
    ).rejects.toThrow("clinic_patient_missing");
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
  });

  it("recovers verified state using GETs only", async () => {
    const ready = patient({ plan_id: 204, plan_expiry_date: activeExpiry, tags: [50, 10] });
    const mock = provider([ready]);
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ trialId, providerPatientId: 77 }),
      "reconcile",
    );
    expect(result.patientId).toBe(77);
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
  });

  it("binds the receipt hash to the current financial version", async () => {
    const ready = patient({ plan_id: 204, plan_expiry_date: activeExpiry, tags: [50, 10] });
    const mock = provider([ready]);
    const first = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ trialId, providerPatientId: 77 }),
      "reconcile",
    );
    const second = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({
        trialId,
        providerPatientId: 77,
        version: "b".repeat(64),
      }),
      "reconcile",
    );
    expect(first.patientId).toBe(second.patientId);
    expect(first.receiptHash).not.toBe(second.receiptHash);
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
  });

  it("rejects a marker-filter result whose persisted marker does not match", async () => {
    const mock = provider([patient({ extra_fields: { eva_trial_id: "not-the-trial" } })]);
    const fetcher: typeof fetch = async (input, init = {}) => {
      const url = new URL(String(input));
      if (url.searchParams.has("extra_fields__eva_trial_id")) {
        return new Response(
          JSON.stringify({
            count: 1,
            next: null,
            previous: null,
            results: [patient({ extra_fields: { eva_trial_id: "not-the-trial" } })],
          }),
          { headers: { "content-type": "application/json" } },
        );
      }
      return mock.fetcher(input, init);
    };
    await expect(
      syncClinicFinancialPlan(
        fetcher,
        config,
        paid({ trialId, providerPatientId: 77 }),
        "provision",
      ),
    ).rejects.toThrow("clinic_patient_identity_drift");
    expect(mock.calls.some((call) => call.method !== "GET")).toBe(false);
  });

  it("keeps unmanaged tags and replaces stale managed state with ATRASADO", async () => {
    const mock = provider([
      patient({ status: "ACTIVE", plan_id: 204, plan_expiry_date: activeExpiry, tags: [50, 10] }),
    ]);
    await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({
        financialStatus: "ATRASADO",
        providerPlanId: null,
        coverageUntil: null,
        trialId,
        providerPatientId: 77,
      }),
      "provision",
    );
    expect(mock.rows[0].tags).toEqual([50, 11]);
    expect(mock.rows[0].plan_id).toBe(0);
    expect(mock.rows[0].status).toBe("INACTIVE");
  });

  it("fails closed when status toggle is forbidden and returns no receipt", async () => {
    const mock = provider([
      patient({ status: "ACTIVE", plan_id: 204, plan_expiry_date: activeExpiry, tags: [50, 10] }),
    ]);
    const fetcher: typeof fetch = async (input, init = {}) => {
      if (String(input).includes("toggle-patient-status")) return new Response("", { status: 403 });
      return mock.fetcher(input, init);
    };
    await expect(
      syncClinicFinancialPlan(
        fetcher,
        config,
        paid({
          financialStatus: "CANCELADO",
          providerPlanId: null,
          coverageUntil: null,
          trialId,
          providerPatientId: 77,
        }),
        "provision",
      ),
    ).rejects.toThrow("clinic_patient_status_toggle_forbidden");
  });

  it("withholds a blocked-state receipt if the final provider GET remains ACTIVE", async () => {
    const mock = provider([
      patient({ status: "ACTIVE", plan_id: 204, plan_expiry_date: activeExpiry, tags: [50, 10] }),
    ]);
    const fetcher: typeof fetch = async (input, init = {}) => {
      if (String(input).includes("toggle-patient-status"))
        return new Response(JSON.stringify({ ok: true }), {
          headers: { "content-type": "application/json" },
        });
      return mock.fetcher(input, init);
    };
    await expect(
      syncClinicFinancialPlan(
        fetcher,
        config,
        paid({
          financialStatus: "CANCELADO",
          providerPlanId: null,
          coverageUntil: null,
          trialId,
          providerPatientId: 77,
        }),
        "provision",
      ),
    ).rejects.toThrow("clinic_financial_plan_final_verification_failed");
  });

  it("does not create missing managed tags during read-only reconciliation", async () => {
    const mock = provider(
      [patient({ plan_id: 204, plan_expiry_date: activeExpiry, tags: [50, 10] })],
      [{ id: 10, name: "PAGANTE" }],
    );
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({ trialId, providerPatientId: 77 }),
        "reconcile",
      ),
    ).rejects.toThrow("clinic_managed_tag_missing");
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
  });

  it("rejects provider identity drift", async () => {
    const mock = provider([patient({ id: 78 })]);
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({ trialId, providerPatientId: 77 }),
        "provision",
      ),
    ).rejects.toThrow("clinic_patient_binding_required");
  });

  it("never creates a patient for a blocked financial state", async () => {
    const mock = provider([]);
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({
          financialStatus: "CANCELADO",
          providerPlanId: null,
          coverageUntil: null,
          allowCreate: true,
          provisioningId,
        }),
        "provision",
      ),
    ).rejects.toThrow("clinic_financial_patient_creation_denied");
    expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
  });

  it("re-adopts a patient an earlier, reset sync already marked for this client", async () => {
    // The owner's case: a previous paid click stamped eva_client_id + an older lease in
    // LSX, then that sync was reset in EVA (no providerPatientId). The marker lookup used
    // to bind it and fail with clinic_patient_binding_required on every new click.
    const oldLease = "0f9c8a8e-3c1d-4a8e-9a55-0d6f8a1c2b3d";
    const mock = provider([
      patient({
        extra_fields: {
          origem: "painel",
          eva_client_id: clientId,
          eva_financial_sync_id: oldLease,
        },
        phone: "41996442992",
      }),
    ]);
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ allowCreate: true, provisioningId, phone: "5541996442992" }),
      "provision",
    );
    expect(result.patientId).toBe(77);
    expect(mock.rows[0].extra_fields).toEqual({
      origem: "painel",
      eva_client_id: clientId,
      eva_financial_sync_id: provisioningId,
    });
    expect(mock.calls.some((call) => call.url.pathname.endsWith("create-patient/"))).toBe(false);
  });

  it("adopts when LSX ignores the extra_fields filter and answers the CPF row", async () => {
    const mock = provider([patient({ extra_fields: {}, phone: "41996442992" })]);
    const fetcher: typeof fetch = async (input, init) => {
      const url = new URL(String(input));
      if (url.pathname.endsWith("filter-patients/"))
        for (const key of [...url.searchParams.keys()])
          if (key.startsWith("extra_fields__")) url.searchParams.delete(key);
      return mock.fetcher(url.toString(), init);
    };
    const result = await syncClinicFinancialPlan(
      fetcher,
      config,
      paid({ allowCreate: true, provisioningId, phone: "5541996442992" }),
      "provision",
    );
    expect(result.patientId).toBe(77);
  });

  it("never takes over a CPF row marked for another EVA client", async () => {
    const mock = provider([
      patient({
        extra_fields: { eva_client_id: "9b7c1f0e-2d3a-4b5c-8d9e-0f1a2b3c4d5e" },
        phone: "41996442992",
      }),
    ]);
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({ allowCreate: true, provisioningId, phone: "5541996442992" }),
        "provision",
      ),
    ).rejects.toThrow("clinic_patient_identity_drift");
    expect(mock.calls.every((call) => call.method === "GET")).toBe(true);
  });
});

describe("syncClinicFinancialPlan: degustação (20261026210000)", () => {
  it("activates a trial patient as Individual with the Degustação tag, not Pagante", async () => {
    const mock = provider([patient({ status: "INACTIVE", plan_id: 0, tags: [50, 12] })]);
    const result = await syncClinicFinancialPlan(
      mock.fetcher,
      config,
      paid({ providerPlanId: 203, lsxTag: "TRIAL", trialId, providerPatientId: 77 }),
      "provision",
    );
    expect(mock.rows[0].plan_id).toBe(203);
    expect(mock.rows[0].status).toBe("ACTIVE");
    expect(mock.rows[0].tags).toEqual([50, 13]);
    expect(result).toMatchObject({ patientId: 77, tagId: 13 });
  });

  it("refuses the Degustação tag on a state that is not PAGANTE", async () => {
    const mock = provider([patient()]);
    await expect(
      syncClinicFinancialPlan(
        mock.fetcher,
        config,
        paid({
          financialStatus: "CANCELADO",
          providerPlanId: null,
          coverageUntil: null,
          lsxTag: "TRIAL",
          trialId,
          providerPatientId: 77,
        }),
        "provision",
      ),
    ).rejects.toThrow("clinic_financial_plan_input_invalid");
    expect(mock.calls).toHaveLength(0);
  });
});
