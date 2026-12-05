// Exercises the real HTTP handler against a simulated atomic claim. This is
// NOT a PostgreSQL concurrency proof; database certification is a separate gate.
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

const mock = vi.hoisted(() => ({
  userRpc: vi.fn(),
  serviceRpc: vi.fn(),
  from: vi.fn(),
  available: vi.fn(),
  doctors: vi.fn(),
  create: vi.fn(),
  gate: "1",
  handler: null as null | ((request: Request) => Promise<Response>),
}));

vi.mock("../../supabase/functions/_shared/mobmedical.ts", () => ({
  getMedicalConfigFromEnv: (base: string) => ({ base, token: "synthetic-only" }),
  listAvailableTimes: mock.available,
  listDoctors: mock.doctors,
  createConsultation: mock.create,
  MobMedicalError: class extends Error {
    constructor(
      message: string,
      readonly status = 500,
    ) {
      super(message);
    }
  },
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", async () => {
  const { z } = await import("zod");
  return {
    z,
    HttpError: class extends Error {
      constructor(
        readonly status: number,
        readonly code: string,
        message: string,
      ) {
        super(message);
      }
    },
    createServiceClient: () => ({ rpc: mock.serviceRpc, from: mock.from }),
    createUserClient: () => ({ rpc: mock.userRpc }),
    handlePreflight: () => null,
    requirePost: () => undefined,
    requireUser: async () => ({ id: "synthetic-user" }),
    readValidatedJson: async (request: Request, schema: { parse: (v: unknown) => unknown }) =>
      schema.parse(await request.json()),
    jsonResponse: (_request: Request, status: number, body: unknown) =>
      Response.json(body, { status }),
    errorResponse: (_request: Request, error: { status?: number; code?: string }) =>
      Response.json({ ok: false, error: error.code }, { status: error.status ?? 500 }),
    logEvent: vi.fn(),
  };
});

const requestId = "11111111-1111-4111-8111-111111111111";
const attemptId = "22222222-2222-4222-8222-222222222222";
let state: string;
let claimFailure: boolean;
let patientDocumentFailure: boolean;
let patientDocument: unknown;
let requestedDoctor: string | null;
let paymentGate: { required: boolean; paid: boolean } | null;
const record = () => ({
  id: requestId,
  status: state,
  empresa_id: "company",
  product_id: "product",
  beneficiary_client_id: "patient",
  requested_specialty: "specialty",
  requested_date: "2026-10-01",
  requested_time: "10:00",
  requested_doctor: requestedDoctor,
});
const call = (body: Record<string, unknown> = { request_id: requestId, action: "commit" }) =>
  mock.handler!(
    new Request("https://unit.invalid/clinic", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
    }),
  );

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: typeof mock.handler) => {
      mock.handler = handler;
    },
    env: { get: () => mock.gate },
  });
  vi.stubGlobal(
    "fetch",
    vi.fn(() => {
      throw new Error("NETWORK_FORBIDDEN");
    }),
  );
  await import("../../supabase/functions/eva-clinic-appointment/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  state = "AVAILABILITY_CONFIRMED";
  claimFailure = false;
  patientDocumentFailure = false;
  patientDocument = { patientCpf: "00000000000" };
  requestedDoctor = null;
  paymentGate = { required: false, paid: false };
  mock.gate = "1";
  mock.userRpc.mockImplementation(async () => ({
    data: {
      request: record(),
      provider: {
        enabled: true,
        configured: true,
        defaultAgentId: "agent",
        baseUrl: "https://provider.invalid",
        providerKey: "MOBIMEDICAL",
        effectMode: "ACTIVE",
      },
    },
    error: null,
  }));
  mock.available.mockResolvedValue(["10:00"]);
  mock.doctors.mockResolvedValue([]);
  mock.create.mockResolvedValue({ consultation_code: "synthetic-reference" });
  mock.from.mockImplementation(() => ({
    insert: () => ({
      select: () => ({ single: async () => ({ data: { id: "appointment" }, error: null }) }),
    }),
  }));
  mock.serviceRpc.mockImplementation(async (name: string, args: Record<string, unknown>) => {
    if (name === "eva_clinic_paid_consultation_gate") {
      // listSpecialties is not mocked: the name is never resolved, so no price is recorded.
      expect(args).toEqual({ p_request_id: requestId, p_specialty_name: null });
      return paymentGate
        ? { data: paymentGate, error: null }
        : { data: null, error: { message: "gate unavailable" } };
    }
    if (name === "eva_clinic_patient_document") {
      expect(args).toEqual({ p_actor_user_id: "synthetic-user", p_request_id: requestId });
      return patientDocumentFailure
        ? { data: null, error: { message: "identity unavailable" } }
        : { data: patientDocument, error: null };
    }
    if (name === "eva_clinic_provider_claim") {
      if (claimFailure) return { data: null, error: { message: "claim unavailable" } };
      if (["CONFIRMED", "UNKNOWN"].includes(state))
        return { data: { outcome: state, request: record() }, error: null };
      if (state === "COMMIT_PENDING")
        return { data: { outcome: "IN_PROGRESS", request: record() }, error: null };
      state = "COMMIT_PENDING"; // synchronous transition simulates an atomic database claim
      return { data: { outcome: "CLAIMED", attemptId, request: record() }, error: null };
    }
    if (name === "eva_clinic_provider_complete") {
      expect(args.p_attempt_id).toBe(attemptId);
      state = String(args.p_status);
      return {
        data: {
          request: {
            ...record(),
            appointment_id: args.p_appointment_id,
            provider_reference: args.p_provider_reference,
          },
          status: state,
        },
        error: null,
      };
    }
    if (name === "eva_clinic_provider_reconcile") {
      if (!["COMMIT_PENDING", "CONFIRMED", "UNKNOWN"].includes(state))
        state = String(args.p_status);
      return { data: { request: record() }, error: null };
    }
    throw new Error(`Unexpected RPC: ${name}`);
  });
});

describe("clinic commit handler with atomic-claim simulation", () => {
  it("rejects an unowned request before provider work or service mutations", async () => {
    mock.userRpc.mockResolvedValueOnce({ data: null, error: { message: "request forbidden" } });
    const response = await call({ request_id: requestId, action: "recheck" });
    expect(response.status).toBe(403);
    expect(mock.userRpc).toHaveBeenCalledWith("eva_clinic_authorized_request", {
      p_request_id: requestId,
    });
    expect(mock.available).not.toHaveBeenCalled();
    expect(mock.create).not.toHaveBeenCalled();
    expect(mock.serviceRpc).not.toHaveBeenCalled();
  });

  it.each([
    { doctors: [] },
    { doctors: [{ id: "different-doctor", is_real: true }] },
    { doctors: [{ id: "selected-doctor" }] },
    {
      doctors: [
        { id: "selected-doctor", is_real: true },
        { id: "selected-doctor", is_real: false },
      ],
    },
  ])("rejects an unavailable or ambiguous doctor before any mutation (%j)", async ({ doctors }) => {
    requestedDoctor = "selected-doctor";
    mock.doctors.mockResolvedValue(doctors);
    const response = await call();
    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ error: "clinic_selected_doctor_unavailable" });
    expect(mock.serviceRpc).not.toHaveBeenCalled();
    expect(mock.create).not.toHaveBeenCalled();
    expect(mock.from).not.toHaveBeenCalled();
  });

  it.each([true, false])("derives is_real_doctor=%s from the provider catalog", async (isReal) => {
    requestedDoctor = "selected-doctor";
    mock.doctors.mockResolvedValue([{ id: "selected-doctor", is_real: isReal }]);
    const response = await call();
    expect(response.status).toBe(200);
    expect(mock.doctors).toHaveBeenCalledWith(
      { specialty: "specialty", date: "2026-10-01", time: "10:00" },
      expect.any(Object),
    );
    expect(mock.create).toHaveBeenCalledWith(
      expect.objectContaining({ doctor_id: "selected-doctor", is_real_doctor: isReal }),
      expect.any(Object),
    );
  });

  it("can retry a failed doctor lookup without claiming or creating prematurely", async () => {
    requestedDoctor = "selected-doctor";
    mock.doctors.mockRejectedValueOnce(new Error("provider unavailable"));
    const failed = await call();
    expect(failed.status).toBeGreaterThanOrEqual(400);
    expect(mock.serviceRpc).not.toHaveBeenCalled();
    expect(mock.create).not.toHaveBeenCalled();
    expect(state).toBe("AVAILABILITY_CONFIRMED");
    mock.doctors.mockResolvedValue([{ id: "selected-doctor", is_real: true }]);
    expect((await call()).status).toBe(200);
    expect(mock.create).toHaveBeenCalledTimes(1);
    expect((await call()).status).toBe(200);
    expect(mock.create).toHaveBeenCalledTimes(1);
    expect(mock.doctors).toHaveBeenCalledTimes(2);
  });

  it("arbitrates two preclaim snapshots through the atomic claim", async () => {
    let releaseAvailability!: () => void;
    let releaseProvider!: () => void;
    const availabilityBarrier = new Promise<void>((resolve) => {
      releaseAvailability = resolve;
    });
    const providerBarrier = new Promise<void>((resolve) => {
      releaseProvider = resolve;
    });
    mock.available.mockImplementation(async () => {
      await availabilityBarrier;
      return ["10:00"];
    });
    mock.create.mockImplementation(async () => {
      await providerBarrier;
      return { consultation_code: "synthetic-reference" };
    });
    const first = call();
    const second = call();
    await vi.waitFor(() => expect(mock.available).toHaveBeenCalledTimes(2));
    expect(mock.create).not.toHaveBeenCalled();
    releaseAvailability();
    await vi.waitFor(() => expect(mock.create).toHaveBeenCalledTimes(1));
    releaseProvider();
    const responses = await Promise.all([first, second]);
    const bodies = await Promise.all(responses.map((response) => response.json()));
    expect(bodies.map((body) => body.status).sort()).toEqual(["COMMIT_PENDING", "CONFIRMED"]);
    expect(mock.create).toHaveBeenCalledTimes(1);
    expect(
      mock.serviceRpc.mock.calls.filter(([name]) => name === "eva_clinic_provider_claim"),
    ).toHaveLength(2);
  });

  it("allows only one provider create for two concurrent requests", async () => {
    let release!: () => void;
    const pending = new Promise<void>((resolve) => {
      release = resolve;
    });
    mock.create.mockImplementation(async () => {
      await pending;
      return { consultation_code: "synthetic-reference" };
    });
    const first = call();
    await vi.waitFor(() => expect(mock.create).toHaveBeenCalledTimes(1));
    const second = await call();
    release();
    const completed = await first;
    expect(mock.create).toHaveBeenCalledTimes(1);
    expect((await second.json()).status).toBe("COMMIT_PENDING");
    expect((await completed.json()).status).toBe("CONFIRMED");
    expect(mock.serviceRpc.mock.calls.some(([name]) => name.includes("complete"))).toBe(true);
    expect(
      mock.serviceRpc.mock.calls
        .filter(([name]) => name === "eva_clinic_provider_reconcile")
        .every(([, args]) => !["CONFIRMED", "UNKNOWN", "COMMIT_PENDING"].includes(args.p_status)),
    ).toBe(true);
  });

  it.each(["CONFIRMED", "UNKNOWN", "COMMIT_PENDING"])(
    "does not call provider for replay %s",
    async (status) => {
      state = status;
      const response = await call();
      expect((await response.json()).status).toBe(status);
      expect(mock.create).not.toHaveBeenCalled();
      expect(mock.available).not.toHaveBeenCalled();
    },
  );

  it("does not claim or create a paid consultation before the PIX is paid", async () => {
    paymentGate = { required: true, paid: false };
    const response = await call();
    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ error: "clinic_payment_required" });
    expect(mock.serviceRpc.mock.calls.some(([name]) => name === "eva_clinic_provider_claim")).toBe(
      false,
    );
    expect(mock.create).not.toHaveBeenCalled();
  });

  it("reports the payment state on recheck and confirms once paid", async () => {
    paymentGate = { required: true, paid: false };
    const recheck = await call({ request_id: requestId, action: "recheck" });
    expect(await recheck.json()).toMatchObject({ paymentRequired: true, paid: false });
    paymentGate = { required: true, paid: true };
    const response = await call();
    expect(await response.json()).toMatchObject({ ok: true, status: "CONFIRMED" });
    expect(mock.create).toHaveBeenCalledTimes(1);
  });

  it("fails closed when the payment gate is unavailable", async () => {
    paymentGate = null;
    const response = await call();
    expect(response.status).toBe(503);
    expect(mock.create).not.toHaveBeenCalled();
  });

  it("does not create while the real effect gate is OFF", async () => {
    mock.gate = "0";
    const response = await call();
    expect(response.status).toBeGreaterThanOrEqual(400);
    expect(mock.create).not.toHaveBeenCalled();
  });

  it.each([new Error("transport failed"), new DOMException("timeout", "TimeoutError")])(
    "records UNKNOWN after ambiguous transport error",
    async (error) => {
      mock.create.mockRejectedValueOnce(error);
      const response = await call();
      expect(await response.json()).toMatchObject({
        ok: false,
        status: "UNKNOWN",
        blindRetryAllowed: false,
      });
      expect(mock.create).toHaveBeenCalledTimes(1);
      expect(state).toBe("UNKNOWN");
    },
  );

  it("does not confirm a provider response without reference", async () => {
    mock.create.mockResolvedValueOnce({});
    const response = await call();
    expect(await response.json()).toMatchObject({ ok: false, status: "UNKNOWN" });
    expect(state).toBe("UNKNOWN");
    expect(mock.from).not.toHaveBeenCalled();
  });

  it("keeps a logical provider failure UNKNOWN even with a reference", async () => {
    mock.create.mockResolvedValueOnce({ success: false, consultation_code: "ambiguous-reference" });
    const response = await call();
    expect(await response.json()).toMatchObject({ ok: false, status: "UNKNOWN" });
    expect(mock.from).not.toHaveBeenCalled();
    expect(mock.serviceRpc).toHaveBeenCalledWith(
      "eva_clinic_provider_complete",
      expect.objectContaining({
        p_status: "UNKNOWN",
        p_provider_reference: "ambiguous-reference",
        p_attempt_id: attemptId,
      }),
    );
  });

  it("keeps ambiguous completion UNKNOWN without creating again", async () => {
    const original = mock.serviceRpc.getMockImplementation()!;
    mock.serviceRpc.mockImplementation((name: string, args: Record<string, unknown>) =>
      name === "eva_clinic_provider_complete"
        ? Promise.resolve({ data: null, error: { message: "completion unavailable" } })
        : original(name, args),
    );
    const response = await call();
    expect(await response.json()).toMatchObject({
      ok: false,
      status: "UNKNOWN",
      reconciliationPending: true,
    });
    expect(state).toBe("COMMIT_PENDING");
    expect(mock.create).toHaveBeenCalledTimes(1);
    await call();
    expect(mock.create).toHaveBeenCalledTimes(1);
  });

  it("does not create when atomic claim fails", async () => {
    claimFailure = true;
    const response = await call();
    expect(response.status).toBeGreaterThanOrEqual(400);
    expect(mock.create).not.toHaveBeenCalled();
    expect(mock.from).not.toHaveBeenCalled();
  });

  it("requires a canonical server document before claim or provider create", async () => {
    patientDocumentFailure = true;
    const response = await call();
    expect(response.status).toBe(409);
    expect(await response.json()).toMatchObject({ error: "clinic_identity_not_ready" });
    expect(mock.serviceRpc.mock.calls.some(([name]) => name === "eva_clinic_provider_claim")).toBe(
      false,
    );
    expect(mock.create).not.toHaveBeenCalled();
  });

  it.each([null, {}, { patientCpf: "123" }, { patientCpf: 12345678901 }])(
    "rejects malformed canonical document %j without a claim or provider create",
    async (document) => {
      patientDocument = document;
      const response = await call();
      expect(response.status).toBe(409);
      expect(await response.json()).toMatchObject({ error: "clinic_identity_not_ready" });
      expect(
        mock.serviceRpc.mock.calls.some(([name]) => name === "eva_clinic_provider_claim"),
      ).toBe(false);
      expect(mock.create).not.toHaveBeenCalled();
    },
  );

  it("rejects caller-supplied CPF before any provider or RPC work", async () => {
    const response = await call({
      request_id: requestId,
      action: "commit",
      patient_cpf: "11111111111",
    });
    expect(response.status).toBeGreaterThanOrEqual(400);
    expect(mock.userRpc).not.toHaveBeenCalled();
    expect(mock.serviceRpc).not.toHaveBeenCalled();
    expect(mock.create).not.toHaveBeenCalled();
  });

  it("uses only the canonical document in the provider payload", async () => {
    patientDocument = { patientCpf: "12345678901" };
    const response = await call();
    expect(response.status).toBe(200);
    expect(mock.create).toHaveBeenCalledWith(
      expect.objectContaining({ patient_cpf: "12345678901" }),
      expect.any(Object),
    );
    expect(JSON.stringify(mock.create.mock.calls)).not.toContain("00000000000");
  });

  it.each([null, {}, { request: { status: "CONFIRMED" } }])(
    "never confirms a malformed completion receipt %j",
    async (receipt) => {
      const original = mock.serviceRpc.getMockImplementation()!;
      mock.serviceRpc.mockImplementation((name: string, args: Record<string, unknown>) =>
        name === "eva_clinic_provider_complete"
          ? Promise.resolve({ data: receipt, error: null })
          : original(name, args),
      );
      const response = await call();
      expect(response.status).toBe(202);
      expect(await response.json()).toMatchObject({
        ok: false,
        status: "UNKNOWN",
        reconciliationPending: true,
      });
      expect(mock.create).toHaveBeenCalledTimes(1);
      expect(state).toBe("COMMIT_PENDING");
    },
  );
});
