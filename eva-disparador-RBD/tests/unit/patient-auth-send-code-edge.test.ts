// @vitest-environment node
// Synthetic only: no network, Auth, database or provider.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  handlePatientAuthSendCode,
  patientPhoneEnrollText,
} from "../../supabase/functions/eva-patient-auth-send-code/index";
import { patientAuthCodeEmail } from "../../supabase/functions/_shared/patient-auth-code-email";

const DEVICE_ID = "88888888-8888-4888-8888-888888888888";
const TOKEN_HASH = "a".repeat(64);
const mock = vi.hoisted(() => ({
  authorize: vi.fn(),
  rpc: vi.fn(),
  credentials: vi.fn(),
  send: vi.fn(),
  email: vi.fn(),
  env: {} as Record<string, string>,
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
vi.mock("../../supabase/functions/_shared/providers/email.ts", () => ({
  createResendEmailProvider: () => ({ send: mock.email }),
}));

const call = (body: unknown) =>
  handlePatientAuthSendCode(
    new Request("https://synthetic.invalid/eva-patient-auth-send-code", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify(body),
    }),
  );

describe("patient access code delivery Edge", () => {
  beforeEach(() => {
    mock.env = {
      EVA_PATIENT_AUTH_ENABLED: "true",
      RESEND_API_KEY: "synthetic-resend-key",
      EVA_PATIENT_AUTH_EMAIL_FROM: "Portal <portal@example.invalid>",
    };
    vi.stubGlobal("Deno", { env: { get: (key: string) => mock.env[key] } });
    mock.authorize.mockReset().mockResolvedValue(undefined);
    mock.credentials.mockReset().mockResolvedValue({ instance_token: "synthetic-token" });
    mock.send.mockReset().mockResolvedValue({ messageId: "synthetic-message" });
    mock.email.mockReset().mockResolvedValue({ providerMessageId: "synthetic-email" });
    mock.rpc.mockReset().mockImplementation(async (_name: string, args: { p_action: string }) => {
      if (args.p_action === "email_claim")
        return { data: { email: "paciente@example.invalid" }, error: null };
      if (args.p_action === "phone_enroll_claim")
        return {
          data: {
            device_id: DEVICE_ID,
            instance_name: "synthetic-instance",
            api_url: "https://provider.invalid",
            phone: "+5541999998888",
            outbox_id: DEVICE_ID,
          },
          error: null,
        };
      return { data: { completed: true }, error: null };
    });
  });
  afterEach(() => vi.unstubAllGlobals());

  it("writes fixed Portuguese texts with the code and no CPF, phone or link", () => {
    for (const kind of ["login", "copy"] as const) {
      const email = patientAuthCodeEmail("012345", kind);
      expect(email.subject).toBe("Seu código de acesso ao Portal MobiMedical");
      expect(email.text).toContain("012345");
      expect(email.text).not.toMatch(/https?:|\d{11}/);
    }
    expect(patientAuthCodeEmail("012345", "copy").text).toContain(
      "WhatsApp e também para este e-mail",
    );
    expect(patientPhoneEnrollText("012345")).toContain("confirmar este celular");
  });

  it("e-mails the code only to the address the database returns, then records it", async () => {
    const response = await call({ kind: "email", tokenHash: TOKEN_HASH, code: "012345" });
    expect(await response.json()).toEqual({ sent: true });
    expect(mock.email).toHaveBeenCalledWith(
      expect.objectContaining({
        to: "paciente@example.invalid",
        from: "Portal <portal@example.invalid>",
        text: expect.stringContaining("012345"),
      }),
    );
    expect(mock.rpc.mock.calls.map(([, args]) => args.p_action)).toEqual([
      "email_claim",
      "email_finish",
    ]);
    expect(mock.rpc.mock.calls[0][1].p_payload).toEqual({ token_hash: TOKEN_HASH });
    expect(mock.send).not.toHaveBeenCalled();
  });

  it("sends the phone code by WhatsApp to the number the database returns", async () => {
    const response = await call({ kind: "phone", tokenHash: TOKEN_HASH, code: "654321" });
    expect(await response.json()).toEqual({ sent: true });
    expect(mock.send).toHaveBeenCalledWith(
      expect.objectContaining({ id: DEVICE_ID, provider: "uazapi" }),
      "+5541999998888",
      expect.stringContaining("654321"),
      expect.objectContaining({ presenceDelayMs: 0 }),
    );
    expect(mock.rpc.mock.calls[1][1]).toMatchObject({
      p_action: "phone_enroll_finish",
      p_payload: { token_hash: TOKEN_HASH, confirmed: true, message_id: "synthetic-message" },
    });
    expect(mock.email).not.toHaveBeenCalled();
  });

  it("sends nothing for a replayed or unknown reservation", async () => {
    mock.rpc.mockResolvedValueOnce({ data: {}, error: null });
    const response = await call({ kind: "email", tokenHash: TOKEN_HASH, code: "012345" });
    expect(await response.json()).toEqual({ sent: false });
    expect(mock.email).not.toHaveBeenCalled();
    expect(mock.rpc).toHaveBeenCalledTimes(1);
  });

  it("records an unconfigured e-mail provider as not sent", async () => {
    delete mock.env.EVA_PATIENT_AUTH_EMAIL_FROM;
    const response = await call({ kind: "email", tokenHash: TOKEN_HASH, code: "012345" });
    expect(await response.json()).toEqual({ sent: false });
    expect(mock.email).not.toHaveBeenCalled();
    expect(mock.rpc.mock.calls[1][1].p_payload).toMatchObject({ confirmed: false });
  });

  it.each([
    {},
    { kind: "sms", tokenHash: TOKEN_HASH, code: "012345" },
    { kind: "email", tokenHash: "short", code: "012345" },
    { kind: "email", tokenHash: TOKEN_HASH, code: "12345" },
  ])("rejects body %j before the database", async (body) => {
    const response = await call(body);
    expect(response.status).toBe(400);
    expect(mock.rpc).not.toHaveBeenCalled();
  });

  it("refuses callers without the service credential", async () => {
    const { HttpError } = await import("../../supabase/functions/_shared/request-security.ts");
    mock.authorize.mockRejectedValueOnce(new (HttpError as new (status: number) => Error)(401));
    const response = await call({ kind: "email", tokenHash: TOKEN_HASH, code: "012345" });
    expect(response.status).toBe(401);
    expect(mock.rpc).not.toHaveBeenCalled();
  });
});
