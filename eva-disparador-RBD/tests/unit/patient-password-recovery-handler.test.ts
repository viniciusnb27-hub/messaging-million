import { createHash } from "node:crypto";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

type Handler = (request: Request) => Promise<Response>;
const m = vi.hoisted(() => ({ handler: null as Handler | null, rpc: vi.fn(), update: vi.fn() }));

vi.mock("../../supabase/functions/_shared/request-security.ts", () => ({
  createServiceClient: () => ({ rpc: m.rpc, auth: { admin: { updateUserById: m.update } } }),
}));

beforeAll(async () => {
  vi.stubGlobal("Deno", {
    serve: (handler: Handler) => {
      m.handler = handler;
    },
    env: {
      get: (name: string) =>
        name === "SUPABASE_SERVICE_ROLE_KEY"
          ? "unit-service-role-key-with-32-characters"
          : undefined,
    },
  });
  await import("../../supabase/functions/eva-patient-password-recovery/index.ts");
});
afterAll(() => vi.unstubAllGlobals());
beforeEach(() => {
  vi.clearAllMocks();
  m.rpc.mockImplementation(async (name: string) =>
    name === "eva_patient_password_recovery_aliases"
      ? { data: { outcome: "AVAILABLE", aliases: ["12345678901", "5511999999999"] }, error: null }
      : name === "eva_patient_password_recovery_verify"
        ? {
            data: {
              outcome: "PASSWORD_UPDATE_CLAIMED",
              aliases: ["12345678901", "5511999999999"],
              userId: "11111111-1111-4111-8111-111111111111",
            },
            error: null,
          }
        : name === "eva_auth_revoke_user_sessions"
          ? { data: { outcome: "REVOKED", sessions: 1, refreshTokens: 1 }, error: null }
          : { data: { outcome: "CONSUMED" }, error: null },
  );
  m.update.mockResolvedValue({ error: null });
});

describe("patient WhatsApp recovery handler", () => {
  it("claims OTP, changes password, and consumes exactly once", async () => {
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ completed: true });
    expect(m.rpc.mock.calls[0]).toEqual([
      "eva_patient_password_recovery_aliases",
      { p_recovery_id: "11111111-1111-4111-8111-111111111111" },
    ]);
    expect(m.rpc.mock.calls[1][1]).toEqual({
      p_recovery_id: "11111111-1111-4111-8111-111111111111",
      p_otp_sha256: expect.stringMatching(/^[a-f0-9]{64}$/),
    });
    // Item 25: HMAC with a pepper, never the bare SHA-256 of the six digits.
    expect(m.rpc.mock.calls[1][1].p_otp_sha256).not.toBe(
      createHash("sha256").update("123456").digest("hex"),
    );
    expect(m.update).toHaveBeenCalledWith("11111111-1111-4111-8111-111111111111", {
      password: "a-secure-password-123",
    });
    // Pente fino auth: every old session dies right after the password change.
    const names = m.rpc.mock.calls.map(([name]) => name);
    expect(names.indexOf("eva_auth_revoke_user_sessions")).toBe(2);
    expect(m.rpc).toHaveBeenCalledWith("eva_auth_revoke_user_sessions", {
      p_user_id: "11111111-1111-4111-8111-111111111111",
    });
    expect(m.rpc).toHaveBeenLastCalledWith(
      "eva_patient_password_recovery_consume",
      expect.any(Object),
    );
  });

  it("pente fino auth: a revocation failure keeps the new password and still completes", async () => {
    const original = m.rpc.getMockImplementation()!;
    m.rpc.mockImplementation((name: string) =>
      name === "eva_auth_revoke_user_sessions"
        ? { data: null, error: { message: "failed", code: "XX000" } }
        : original(name),
    );
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(200);
    expect(await response.json()).toEqual({ completed: true });
    expect(m.update).toHaveBeenCalledTimes(1);
    expect(m.rpc).toHaveBeenLastCalledWith(
      "eva_patient_password_recovery_consume",
      expect.any(Object),
    );
    const logged = error.mock.calls.map((args) => String(args[0])).join("\n");
    expect(logged).toContain("patient_password_recovery_sessions_not_revoked");
    expect(logged).toContain("high");
    // Tenta uma vez mais antes do alerta.
    expect(
      m.rpc.mock.calls.filter(([name]) => name === "eva_auth_revoke_user_sessions"),
    ).toHaveLength(2);
    error.mockRestore();
  });

  it("pente fino auth: a revocation that fails once and works on retry raises no alert", async () => {
    const original = m.rpc.getMockImplementation()!;
    let attempts = 0;
    m.rpc.mockImplementation((name: string) => {
      if (name !== "eva_auth_revoke_user_sessions") return original(name);
      attempts += 1;
      return attempts === 1
        ? { data: null, error: { message: "failed", code: "XX000" } }
        : { data: { outcome: "REVOKED", sessions: 1, refreshTokens: 1, devices: 1 }, error: null };
    });
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(200);
    expect(attempts).toBe(2);
    expect(error.mock.calls.map((args) => String(args[0])).join("\n")).not.toContain(
      "patient_password_recovery_sessions_not_revoked",
    );
    error.mockRestore();
  });

  it("does not change password when atomic OTP claim fails", async () => {
    m.rpc.mockResolvedValue({ data: { outcome: "UNAVAILABLE" }, error: null });
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(202);
    expect(m.update).not.toHaveBeenCalled();
  });

  it("does not change password when the claimed OTP result is not the expected atomic state", async () => {
    m.rpc.mockImplementation(async (name: string) =>
      name === "eva_patient_password_recovery_aliases"
        ? { data: { outcome: "AVAILABLE", aliases: [] }, error: null }
        : name === "eva_patient_password_recovery_verify"
          ? {
              data: { outcome: "VERIFIED", userId: "11111111-1111-4111-8111-111111111111" },
              error: null,
            }
          : { data: { outcome: "CONSUMED" }, error: null },
    );
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(202);
    expect(m.update).not.toHaveBeenCalled();
  });

  it("rejects a password equal to a private phone or CPF alias", async () => {
    const syntheticCpf = "12345678901";
    const formattedAlias = syntheticCpf.replace(/^(\d{3})(\d{3})(\d{3})(\d{2})$/, "$1.$2.$3-$4");
    m.rpc.mockImplementation(async (name: string) =>
      name === "eva_patient_password_recovery_aliases"
        ? { data: { outcome: "AVAILABLE", aliases: [syntheticCpf] }, error: null }
        : { data: { outcome: "CONSUMED" }, error: null },
    );
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: formattedAlias,
        }),
      }),
    );
    expect(response.status).toBe(202);
    // Item 20: refused before the verify, so the code is not spent.
    expect(m.rpc).toHaveBeenCalledTimes(1);
    expect(m.rpc).not.toHaveBeenCalledWith(
      "eva_patient_password_recovery_verify",
      expect.anything(),
    );
    expect(m.update).not.toHaveBeenCalled();
  });

  it("does not report completion or consume after an Auth failure", async () => {
    m.update.mockResolvedValue({ error: { message: "unavailable" } });
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(m.rpc).toHaveBeenCalledTimes(2);
    expect(m.rpc).not.toHaveBeenCalledWith("eva_auth_revoke_user_sessions", expect.anything());
  });

  it("does not expose aliases or report completion when the receipt fails", async () => {
    const original = m.rpc.getMockImplementation()!;
    m.rpc.mockImplementation((name: string) =>
      name === "eva_patient_password_recovery_consume"
        ? { data: null, error: { message: "failed" } }
        : original(name),
    );
    const response = await m.handler!(
      new Request("https://unit.invalid", {
        method: "POST",
        body: JSON.stringify({
          recoveryChallenge: "11111111-1111-4111-8111-111111111111",
          otp: "123456",
          password: "a-secure-password-123",
        }),
      }),
    );
    expect(response.status).toBe(202);
    expect(await response.json()).toEqual({ accepted: true });
    expect(m.update).toHaveBeenCalledTimes(1);
  });

  it("item 25: o hash do código muda com o desafio", async () => {
    const send = (challenge: string) =>
      m.handler!(
        new Request("https://unit.invalid", {
          method: "POST",
          body: JSON.stringify({
            recoveryChallenge: challenge,
            otp: "123456",
            password: "a-secure-password-123",
          }),
        }),
      );
    await send("11111111-1111-4111-8111-111111111111");
    await send("22222222-2222-4222-8222-222222222222");
    const hashes = m.rpc.mock.calls
      .filter(([name]) => name === "eva_patient_password_recovery_verify")
      .map(([, args]) => args.p_otp_sha256);
    expect(hashes).toHaveLength(2);
    expect(hashes[0]).not.toBe(hashes[1]);
  });
});
