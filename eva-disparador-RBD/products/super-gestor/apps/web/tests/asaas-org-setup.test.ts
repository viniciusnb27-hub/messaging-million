import { beforeEach, describe, expect, it, vi } from "vitest";

const invoke = vi.fn();
const maybeSingle = vi.fn();
const eq = vi.fn(() => ({ maybeSingle }));
const select = vi.fn(() => ({ eq }));
const from = vi.fn(() => ({ select }));

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "EVA Flow",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));

vi.mock("../src/lib/supabase", () => ({ supabase: { from, functions: { invoke } } }));

const { fetchAsaasOrgSetup, mapAsaasOrgSetupRow, runAsaasOrgSetup } =
  await import("../src/lib/asaas-org-setup");

describe("asaas-org-setup", () => {
  beforeEach(() => vi.clearAllMocks());

  it("reads the secret-free view", async () => {
    maybeSingle.mockResolvedValueOnce({
      data: {
        asaas_environment: "SANDBOX",
        asaas_key_configured: true,
        asaas_connection_status: "OK",
        asaas_webhook_registered: true,
      },
      error: null,
    });
    const status = await fetchAsaasOrgSetup("org-1");
    expect(from).toHaveBeenCalledWith("app_org_asaas_setup");
    expect(status.connectionStatus).toBe("OK");
    expect(status.webhookRegistered).toBe(true);
  });

  it("defaults to untested when the row is missing", () => {
    expect(mapAsaasOrgSetupRow(null, "org-1").connectionStatus).toBe("UNTESTED");
  });

  it("calls the edge function without any key or token", async () => {
    invoke.mockResolvedValueOnce({ data: { ok: true, asaasConnectionStatus: "OK" }, error: null });
    await expect(runAsaasOrgSetup({ organizationId: "org-1", action: "test" })).resolves.toBe(
      "Conexão com o Asaas confirmada.",
    );
    expect(invoke).toHaveBeenCalledWith("gestor-asaas-org-setup", {
      body: { organizationId: "org-1", action: "test" },
    });
  });

  it("requires an e-mail before registering the webhook", async () => {
    await expect(
      runAsaasOrgSetup({
        organizationId: "org-1",
        action: "register_webhook",
        notificationEmail: "x",
      }),
    ).rejects.toThrow("Informe o e-mail");
    expect(invoke).not.toHaveBeenCalled();
  });

  it("translates the error code returned by the function", async () => {
    invoke.mockResolvedValueOnce({
      data: null,
      error: {
        context: new Response(JSON.stringify({ error: { code: "asaas_org_setup_forbidden" } }), {
          status: 403,
        }),
      },
    });
    await expect(runAsaasOrgSetup({ organizationId: "org-1", action: "test" })).rejects.toThrow(
      "Só o proprietário da empresa ou a equipe Yatta pode fazer isso.",
    );
  });

  it("reports a refused key from the test", async () => {
    invoke.mockResolvedValueOnce({
      data: { ok: false, asaasConnectionStatus: "FAILED", errorCode: "asaas_unauthorized" },
      error: null,
    });
    await expect(runAsaasOrgSetup({ organizationId: "org-1", action: "test" })).rejects.toThrow(
      "O Asaas recusou a chave",
    );
  });
});
