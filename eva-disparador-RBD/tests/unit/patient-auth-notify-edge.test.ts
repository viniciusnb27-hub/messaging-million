// @vitest-environment node
// Synthetic only: no network, Auth, database or provider.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  handlePatientAuthNotify,
  patientAuthNoticeText,
} from "../../supabase/functions/eva-patient-auth-notify/index";

const NOTICE_ID = "77777777-7777-4777-8777-777777777777";
const DEVICE_ID = "88888888-8888-4888-8888-888888888888";
const mock = vi.hoisted(() => ({
  authorize: vi.fn(),
  rpc: vi.fn(),
  credentials: vi.fn(),
  send: vi.fn(),
}));
vi.mock("../../supabase/functions/_shared/request-security.ts", () => {
  class HttpError extends Error {
    constructor(readonly status: number) {
      super("synthetic");
    }
  }
  return {
    HttpError,
    createServiceClient: () => ({ rpc: mock.rpc }),
    getDeviceCredentials: mock.credentials,
    requireInternalOrServiceRoleRequest: mock.authorize,
  };
});
vi.mock("../../supabase/functions/_shared/whatsappProvider.ts", () => ({ sendText: mock.send }));
vi.mock("../../supabase/functions/_shared/patient-self-registration.ts", () => ({
  validUuid: (value: unknown) => typeof value === "string" && /^[a-f0-9-]{36}$/.test(value),
}));

const call = (body: unknown = { noticeId: NOTICE_ID }) =>
  handlePatientAuthNotify(
    new Request("https://synthetic.invalid/eva-patient-auth-notify", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
    }),
  );

describe("patient auth security notice", () => {
  beforeEach(() => {
    vi.stubGlobal("Deno", {
      env: { get: (key: string) => (key === "EVA_PATIENT_AUTH_ENABLED" ? "true" : undefined) },
    });
    mock.authorize.mockReset().mockResolvedValue(undefined);
    mock.credentials.mockReset().mockResolvedValue({ instance_token: "synthetic-token" });
    mock.send.mockReset().mockResolvedValue({ messageId: "synthetic-message" });
    mock.rpc.mockReset().mockImplementation(async (_name: string, args: { p_action: string }) => {
      if (args.p_action === "notice_claim")
        return {
          data: {
            device_id: DEVICE_ID,
            instance_name: "synthetic-instance",
            api_url: "https://provider.invalid",
            phone: "+5541999998888",
            kind: "NEW_DEVICE_LOGIN",
            created_at: "2026-10-16T15:04:00Z",
          },
          error: null,
        };
      return { data: { completed: true }, error: null };
    });
  });
  afterEach(() => vi.unstubAllGlobals());

  it("writes fixed Portuguese text in Brasília time with no PIN, code, CPF or link", () => {
    const login = patientAuthNoticeText("NEW_DEVICE_LOGIN", "2026-10-16T15:04:00Z")!;
    expect(login).toContain("novo acesso");
    expect(login).toContain("16/10/2026 às 12:04");
    expect(login).toContain("Esqueci meu PIN");
    const reset = patientAuthNoticeText("PIN_RESET", "2026-10-16T15:04:00Z")!;
    expect(reset).toContain("PIN da sua conta foi trocado");
    for (const text of [login, reset]) expect(text).not.toMatch(/https?:|\d{6}|\d{11}/);
    expect(patientAuthNoticeText("OTHER", "2026-10-16T15:04:00Z")).toBeNull();
  });

  it("delivers one claimed notice through the dedicated device and records it", async () => {
    const response = await call();
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ sent: true });
    expect(mock.send).toHaveBeenCalledWith(
      expect.objectContaining({
        id: DEVICE_ID,
        provider: "uazapi",
        instance_name: "synthetic-instance",
      }),
      "+5541999998888",
      expect.stringContaining("novo acesso"),
      expect.objectContaining({ presenceDelayMs: 0 }),
    );
    expect(mock.rpc.mock.calls.map(([, args]) => args.p_action)).toEqual([
      "notice_claim",
      "notice_finish",
    ]);
    expect(mock.rpc.mock.calls[1][1].p_payload).toEqual({
      notice_id: NOTICE_ID,
      confirmed: true,
      message_id: "synthetic-message",
    });
  });

  it("sends nothing for a replayed or unknown notice", async () => {
    mock.rpc.mockResolvedValueOnce({ data: {}, error: null });
    const response = await call();
    expect(await response.json()).toEqual({ sent: false });
    expect(mock.send).not.toHaveBeenCalled();
    expect(mock.rpc).toHaveBeenCalledTimes(1);
  });

  it("records an ambiguous provider failure without retrying", async () => {
    mock.send.mockRejectedValueOnce(new Error("timeout"));
    const response = await call();
    expect(await response.json()).toEqual({ sent: false });
    expect(mock.send).toHaveBeenCalledTimes(1);
    expect(mock.rpc.mock.calls[1][1].p_payload).toMatchObject({
      confirmed: false,
      message_id: null,
    });
  });

  it("refuses callers without the service credential before reading the body", async () => {
    const { HttpError } = await import("../../supabase/functions/_shared/request-security.ts");
    mock.authorize.mockRejectedValueOnce(new (HttpError as new (status: number) => Error)(401));
    const response = await call();
    expect(response.status).toBe(401);
    expect(mock.rpc).not.toHaveBeenCalled();
  });

  it.each([{}, { noticeId: "not-a-uuid" }, { noticeId: 7 }])("rejects body %j", async (body) => {
    const response = await call(body);
    expect(response.status).toBe(400);
    expect(mock.rpc).not.toHaveBeenCalled();
  });

  it("stays off while patient auth is disabled", async () => {
    vi.stubGlobal("Deno", { env: { get: () => undefined } });
    const response = await call();
    expect(response.status).toBe(404);
    expect(mock.authorize).not.toHaveBeenCalled();
  });
});
