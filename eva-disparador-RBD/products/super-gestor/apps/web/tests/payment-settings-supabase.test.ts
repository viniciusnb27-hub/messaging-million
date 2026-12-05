import { beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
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

vi.mock("../src/lib/supabase", () => ({ supabase: { from, rpc } }));

const {
  asaasWebhookUrl,
  fetchPaymentSettings,
  resolveOrganizationId,
  setPaymentGateway,
  storeAsaasCredentials,
} = await import("../src/lib/payment-settings");

// Valor falso, só para teste.
const FAKE_KEY = "fake-asaas-key-for-unit-tests-000000";

describe("payment-settings against Supabase", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("uses the project URL for the webhook", () => {
    expect(asaasWebhookUrl()).toBe("https://projeto.supabase.co/functions/v1/gestor-asaas-webhook");
  });

  it("resolves the organization by tenant slug", async () => {
    maybeSingle.mockResolvedValueOnce({ data: { id: "org-uuid" }, error: null });
    await expect(resolveOrganizationId("celomar")).resolves.toBe("org-uuid");
    expect(from).toHaveBeenCalledWith("organizations");
    expect(eq).toHaveBeenCalledWith("slug", "celomar");
  });

  it("reads the app_payment_settings view without secret columns", async () => {
    maybeSingle.mockResolvedValueOnce({
      data: {
        organization_id: "org-uuid",
        gateway: "ASAAS",
        asaas_environment: "SANDBOX",
        asaas_key_configured: true,
        asaas_webhook_configured: true,
        updated_at: null,
      },
      error: null,
    });
    const settings = await fetchPaymentSettings("org-uuid");
    expect(from).toHaveBeenCalledWith("app_payment_settings");
    const [columns] = select.mock.calls[0] as unknown as [string];
    expect(columns).not.toMatch(/key\b|token|secret/i);
    expect(eq).toHaveBeenCalledWith("organization_id", "org-uuid");
    expect(settings).toMatchObject({ asaasKeyConfigured: true, asaasWebhookConfigured: true });
  });

  it("calls command_set_payment_gateway with the docs/28 payload", async () => {
    rpc.mockResolvedValueOnce({ data: null, error: null });
    await setPaymentGateway({
      organizationId: "org-uuid",
      gateway: "MANUAL",
      asaasEnvironment: "SANDBOX",
    });
    expect(rpc).toHaveBeenCalledWith("command_set_payment_gateway", {
      input: { organizationId: "org-uuid", gateway: "MANUAL", asaasEnvironment: "SANDBOX" },
    });
  });

  it("calls command_store_org_asaas_key and omits an empty webhook token", async () => {
    rpc.mockResolvedValueOnce({ data: { ok: true }, error: null });
    await storeAsaasCredentials({
      organizationId: "org-uuid",
      apiKey: `  ${FAKE_KEY}  `,
      webhookToken: " ",
    });
    expect(rpc).toHaveBeenCalledWith("command_store_org_asaas_key", {
      input: { organizationId: "org-uuid", apiKey: FAKE_KEY },
    });
  });

  it("never surfaces the key in a backend error", async () => {
    rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "P0001", message: `rejected key ${FAKE_KEY}` },
    });
    const failure = storeAsaasCredentials({ organizationId: "org-uuid", apiKey: FAKE_KEY });
    await expect(failure).rejects.toThrow("rejected key [oculto]");
    await expect(failure).rejects.not.toThrow(FAKE_KEY);
  });

  it("translates a permission error for non-admins", async () => {
    rpc.mockResolvedValueOnce({
      data: null,
      error: { code: "42501", message: "permission denied" },
    });
    await expect(
      setPaymentGateway({
        organizationId: "org-uuid",
        gateway: "ASAAS",
        asaasEnvironment: "SANDBOX",
      }),
    ).rejects.toThrow("Só o administrador do parceiro pode alterar os recebimentos.");
  });
});
