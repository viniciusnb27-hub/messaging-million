import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;

const mock = vi.hoisted(() => {
  const service = {
    from: vi.fn(),
  };

  return {
    handlers: [] as Handler[],
    service,
    createServiceClient: vi.fn(() => service),
    requireOwnedRecord: vi.fn(async () => undefined),
    requireUser: vi.fn(async () => ({ id: "synthetic-user" })),
    requirePost: vi.fn(() => undefined),
    fetch: vi.fn(async () => new Response("provider must not be reached", { status: 500 })),
  };
});

vi.mock("../../supabase/functions/_shared/request-security.ts", async () => {
  const { z } = await import("zod");
  class HttpError extends Error {
    constructor(
      readonly status: number,
      readonly code: string,
      message: string,
    ) {
      super(message);
    }
  }

  return {
    z,
    HttpError,
    createServiceClient: mock.createServiceClient,
    errorResponse: (_request: Request, error: { status?: number; code?: string }) =>
      Response.json({ error: error.code ?? "internal_error" }, { status: error.status ?? 500 }),
    handlePreflight: () => null,
    jsonResponse: (_request: Request, status: number, body: unknown) =>
      Response.json(body, { status }),
    logEvent: vi.fn(),
    readValidatedJson: async (request: Request, schema: { parse: (value: unknown) => unknown }) =>
      schema.parse(await request.json()),
    requireOwnedRecord: mock.requireOwnedRecord,
    requirePost: mock.requirePost,
    requireUser: mock.requireUser,
  };
});

const agentId = "11111111-1111-4111-8111-111111111111";

function request(body: unknown): Request {
  return new Request("https://unit.invalid/simulator", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(body),
  });
}

let clinicCreateHandler!: Handler;
let mobmedicalHandler!: Handler;

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      mock.handlers.push(handler);
    },
    env: { get: () => undefined },
  });
  vi.stubGlobal("fetch", mock.fetch);

  await import("../../supabase/functions/simulator-clinic-create/index.ts");
  await import("../../supabase/functions/simulator-mobmedical/index.ts");
  [clinicCreateHandler, mobmedicalHandler] = mock.handlers;
});

afterAll(() => vi.unstubAllGlobals());

beforeEach(() => {
  vi.clearAllMocks();
  mock.requireUser.mockResolvedValue({ id: "synthetic-user" });
  mock.requireOwnedRecord.mockResolvedValue(undefined);
  mock.service.from.mockReturnValue({
    select: () => ({
      eq: () => ({
        maybeSingle: async () => ({
          data: {
            enabled: true,
            free_trial_tag_name: "Usuário teste 7 dias",
            free_trial_days: 7,
            free_trial_set_expiry: true,
          },
          error: null,
        }),
      }),
    }),
  });
});

describe("clinical simulator external-effects boundary", () => {
  it("denies legacy clinic creation with structured 403 before any provider or credential access", async () => {
    const response = await clinicCreateHandler(
      request({
        agent_id: agentId,
        payload: { name: "Paciente Dry Run", cpf: "00000000000", phone: "5511999999999" },
      }),
    );

    expect(response.status).toBe(403);
    await expect(response.json()).resolves.toEqual({ error: "external_effects_off" });
    expect(mock.createServiceClient).not.toHaveBeenCalled();
    expect(mock.fetch).not.toHaveBeenCalled();
  });

  it("denies prod mode before clinic context lookup and keeps the provider fetch untouched", async () => {
    const response = await mobmedicalHandler(
      request({ agent_id: agentId, action: "list_specialties", params: {}, mode: "prod" }),
    );

    expect(response.status).toBe(403);
    await expect(response.json()).resolves.toEqual({ error: "external_effects_off" });
    expect(mock.service.from).not.toHaveBeenCalled();
    expect(mock.fetch).not.toHaveBeenCalled();
  });

  it("keeps authenticated dry-run actions synthetic while loading only local clinic settings", async () => {
    const response = await mobmedicalHandler(
      request({ agent_id: agentId, action: "list_specialties", params: {}, mode: "dryrun" }),
    );
    const body = await response.json();

    expect(response.status).toBe(200);
    expect(body).toMatchObject({ ok: true, action: "list_specialties", mode: "dryrun" });
    expect(body.result.map((item: { id: string }) => item.id)).toEqual(["SIM-1", "SIM-2", "SIM-3"]);
    expect(body.result.find((item: { id: string }) => item.id === "SIM-3")).toMatchObject({
      priceRule: "PSICOLOGIA_NUTRICAO",
      subscriberCents: 4990,
    });
    expect(mock.service.from).toHaveBeenCalledWith("agent_clinic_config");
    expect(mock.fetch).not.toHaveBeenCalled();
  });

  it("requires authentication on both simulator handlers", async () => {
    const unauthorized = new Error("unauthorized") as Error & { status: number; code: string };
    unauthorized.status = 401;
    unauthorized.code = "unauthorized";
    mock.requireUser.mockRejectedValue(unauthorized);

    const clinicResponse = await clinicCreateHandler(
      request({
        agent_id: agentId,
        payload: { name: "Paciente Dry Run", cpf: "00000000000" },
      }),
    );
    const mobResponse = await mobmedicalHandler(
      request({ agent_id: agentId, action: "list_specialties", params: {}, mode: "dryrun" }),
    );

    expect(clinicResponse.status).toBe(401);
    expect(mobResponse.status).toBe(401);
    expect(mock.createServiceClient).not.toHaveBeenCalled();
    expect(mock.fetch).not.toHaveBeenCalled();
  });
});
