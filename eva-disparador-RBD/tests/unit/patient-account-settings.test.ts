import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  PatientAccountSettingsError,
  readPatientContactEmail,
  requestPatientAccountDeletion,
  updatePatientContactEmail,
  updatePatientPassword,
} from "@/lib/patient-account-settings";

const authMocks = vi.hoisted(() => ({
  getSession: vi.fn(),
  getUser: vi.fn(),
  setSession: vi.fn(),
  updateUser: vi.fn(),
  createClient: vi.fn(),
}));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { auth: { getSession: authMocks.getSession, getUser: authMocks.getUser } },
}));
vi.mock("@supabase/supabase-js", () => ({ createClient: authMocks.createClient }));

beforeEach(() => {
  vi.resetAllMocks();
  vi.stubEnv("VITE_SUPABASE_URL", "https://supabase.test");
  vi.stubEnv("VITE_SUPABASE_PUBLISHABLE_KEY", "test-publishable-key");
  authMocks.getSession.mockResolvedValue({
    data: { session: { access_token: "captured-access", refresh_token: "captured-refresh" } },
    error: null,
  });
  authMocks.getUser.mockResolvedValue({
    data: {
      user: {
        id: "user-1",
        user_metadata: { patient_contact_email: "contact@example.com", unrelated: "keep" },
      },
    },
    error: null,
  });
  authMocks.setSession.mockResolvedValue({
    data: { user: { id: "user-1" }, session: { access_token: "captured-access" } },
    error: null,
  });
  authMocks.updateUser.mockResolvedValue({ data: { user: { id: "user-1" } }, error: null });
  authMocks.createClient.mockReturnValue({
    auth: { setSession: authMocks.setSession, updateUser: authMocks.updateUser },
  });
});

afterEach(() => {
  vi.unstubAllEnvs();
});

describe("patient account settings", () => {
  it("binds password changes to the captured session in a non-persistent client", async () => {
    await updatePatientPassword("user-1", "a-secure-password");
    expect(authMocks.getSession).toHaveBeenCalledTimes(1);
    expect(authMocks.getUser).toHaveBeenCalledWith("captured-access");
    expect(authMocks.createClient).toHaveBeenCalledWith(
      "https://supabase.test",
      "test-publishable-key",
      {
        auth: {
          persistSession: false,
          autoRefreshToken: false,
          detectSessionInUrl: false,
        },
      },
    );
    expect(authMocks.setSession).toHaveBeenCalledWith({
      access_token: "captured-access",
      refresh_token: "captured-refresh",
    });
    expect(authMocks.updateUser).toHaveBeenCalledWith({ password: "a-secure-password" });
  });

  it("does not create an update client when the captured Auth user is different", async () => {
    authMocks.getUser.mockResolvedValue({ data: { user: { id: "another-user" } }, error: null });
    await expect(updatePatientPassword("user-1", "a-secure-password")).rejects.toMatchObject({
      code: "ACCOUNT_MISMATCH",
    });
    await expect(updatePatientContactEmail("user-1", "contact@example.com")).rejects.toMatchObject({
      code: "ACCOUNT_MISMATCH",
    });
    expect(authMocks.createClient).not.toHaveBeenCalled();
    expect(authMocks.updateUser).not.toHaveBeenCalled();
  });

  it("does not update when the current session is unavailable", async () => {
    authMocks.getSession.mockResolvedValue({ data: { session: null }, error: null });
    await expect(updatePatientContactEmail("user-1", "contact@example.com")).rejects.toMatchObject({
      code: "SESSION",
    });
    expect(authMocks.createClient).not.toHaveBeenCalled();
  });

  it("writes only the optional patient contact key, never Auth.email", async () => {
    await updatePatientContactEmail("user-1", " contact@example.com ");
    expect(authMocks.updateUser).toHaveBeenCalledWith({
      data: { patient_contact_email: "contact@example.com" },
    });
    expect(authMocks.updateUser.mock.calls[0][0]).not.toHaveProperty("email");
  });

  it("stores null when the optional contact email is cleared", async () => {
    await updatePatientContactEmail("user-1", "   ");
    expect(authMocks.updateUser).toHaveBeenCalledWith({ data: { patient_contact_email: null } });
  });

  it("reads saved contact metadata by the captured user token", async () => {
    await expect(readPatientContactEmail("user-1")).resolves.toBe("contact@example.com");
    expect(authMocks.getUser).toHaveBeenCalledWith("captured-access");
    expect(authMocks.createClient).not.toHaveBeenCalled();
  });

  it("rejects invalid input before reading or changing the account", async () => {
    await expect(updatePatientPassword("user-1", "short")).rejects.toBeInstanceOf(
      PatientAccountSettingsError,
    );
    await expect(updatePatientContactEmail("user-1", "not-an-email")).rejects.toMatchObject({
      code: "INVALID_INPUT",
    });
    expect(authMocks.getSession).not.toHaveBeenCalled();
    expect(authMocks.createClient).not.toHaveBeenCalled();
  });

  it("maps recent-login and expired-token errors to safe guidance", async () => {
    authMocks.updateUser.mockResolvedValueOnce({
      data: null,
      error: { code: "reauthentication_needed", message: "Recent login required" },
    });
    await expect(updatePatientPassword("user-1", "a-secure-password")).rejects.toMatchObject({
      code: "REAUTH_REQUIRED",
      message: expect.stringContaining("Saia e entre novamente"),
    });

    authMocks.updateUser.mockResolvedValueOnce({
      data: null,
      error: { status: 401, message: "JWT expired" },
    });
    await expect(updatePatientPassword("user-1", "a-secure-password")).rejects.toMatchObject({
      code: "SESSION",
    });
  });

  it("does not report success when the isolated update response belongs to another user", async () => {
    authMocks.updateUser.mockResolvedValueOnce({
      data: { user: { id: "other-user" } },
      error: null,
    });
    await expect(updatePatientContactEmail("user-1", "contact@example.com")).rejects.toMatchObject({
      code: "ACCOUNT_MISMATCH",
    });
  });
});

describe("patient account deletion request", () => {
  afterEach(() => vi.unstubAllGlobals());

  it("confirms through the dedicated route and returns the data", async () => {
    const data = { requestId: "r", status: "RECEIVED", retentionNotice: "Recebemos." };
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ data }), { status: 200 }));
    vi.stubGlobal("fetch", fetchMock);
    await expect(requestPatientAccountDeletion()).resolves.toEqual(data);
    const [url, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("/api/patient-auth/account/delete-request");
    expect(JSON.parse(String(init.body))).toEqual({ confirmed: true });
  });
});
