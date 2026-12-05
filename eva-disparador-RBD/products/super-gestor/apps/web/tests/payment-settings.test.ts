import { beforeEach, describe, expect, it } from "vitest";
import {
  asaasKeyEnvironmentHint,
  asaasWebhookUrl,
  defaultPaymentSettings,
  fetchPaymentSettings,
  generateWebhookToken,
  mapPaymentSettingsRow,
  resetMockPaymentSettings,
  resolveOrganizationId,
  setPaymentGateway,
  storeAsaasCredentials,
  toSafeError,
  validateAsaasApiKey,
  validateWebhookToken,
} from "../src/lib/payment-settings";

// Valores falsos, só para teste. Nenhuma chave real do Asaas aparece aqui.
const FAKE_KEY = "fake-asaas-key-for-unit-tests-000000";
const FAKE_TOKEN = "f".repeat(64);

describe("payment-settings helpers", () => {
  it("builds the webhook URL from the Supabase project URL", () => {
    expect(asaasWebhookUrl("https://abcdefgh.supabase.co")).toBe(
      "https://abcdefgh.supabase.co/functions/v1/gestor-asaas-webhook",
    );
    expect(asaasWebhookUrl("https://abcdefgh.supabase.co///")).toBe(
      "https://abcdefgh.supabase.co/functions/v1/gestor-asaas-webhook",
    );
  });

  it("generates a 64-char hex webhook token that changes every call", () => {
    const first = generateWebhookToken();
    const second = generateWebhookToken();
    expect(first).toMatch(/^[0-9a-f]{64}$/);
    expect(second).not.toBe(first);
    expect(validateWebhookToken(first)).toBeUndefined();
  });

  it("maps the view row and falls back to safe defaults", () => {
    expect(
      mapPaymentSettingsRow(
        {
          organization_id: "org-1",
          gateway: "MANUAL",
          asaas_environment: "PRODUCTION",
          asaas_key_configured: true,
          asaas_webhook_configured: false,
          updated_at: "2026-10-17T10:00:00Z",
        },
        "ignored",
      ),
    ).toEqual({
      organizationId: "org-1",
      gateway: "MANUAL",
      asaasEnvironment: "PRODUCTION",
      asaasKeyConfigured: true,
      asaasWebhookConfigured: false,
      updatedAt: "2026-10-17T10:00:00Z",
    });
    expect(mapPaymentSettingsRow(null, "org-2", "MANUAL")).toEqual(
      defaultPaymentSettings("org-2", "MANUAL"),
    );
    expect(
      mapPaymentSettingsRow({ gateway: "OUTRO", asaas_key_configured: "true" }, "org-3"),
    ).toMatchObject({ gateway: "ASAAS", asaasEnvironment: "SANDBOX", asaasKeyConfigured: false });
  });

  it("validates the API key without echoing it", () => {
    expect(validateAsaasApiKey("")).toBe("Cole a chave de API do Asaas.");
    expect(validateAsaasApiKey("curta")).toMatch(/incompleta/);
    expect(validateAsaasApiKey("com espaco no meio da chave 123")).toMatch(/espaços/);
    expect(validateAsaasApiKey(FAKE_KEY)).toBeUndefined();
    expect(validateWebhookToken("abc")).toMatch(/32 caracteres/);
  });

  it("hints the key environment from the Asaas prefix", () => {
    expect(asaasKeyEnvironmentHint("$aact_prod_fake")).toBe("PRODUCTION");
    expect(asaasKeyEnvironmentHint("$aact_hmlg_fake")).toBe("SANDBOX");
    expect(asaasKeyEnvironmentHint(FAKE_KEY)).toBeUndefined();
  });

  it("redacts secrets from error messages and translates permission errors", () => {
    const leaked = toSafeError(new Error(`invalid ${FAKE_KEY}`), [FAKE_KEY], "fallback");
    expect(leaked.message).not.toContain(FAKE_KEY);
    expect(leaked.message).toContain("[oculto]");
    expect(toSafeError({ code: "42501", message: "denied" }, [], "fallback").message).toBe(
      "Só o administrador do parceiro pode alterar os recebimentos.",
    );
    expect(toSafeError({}, [], "fallback").message).toBe("fallback");
  });
});

describe("payment-settings mock mode", () => {
  beforeEach(() => resetMockPaymentSettings());

  it("starts with the tenant gateway and nothing configured", async () => {
    const organizationId = await resolveOrganizationId("celomar");
    const settings = await fetchPaymentSettings(organizationId, "MANUAL");
    expect(settings).toMatchObject({
      organizationId: "demo:celomar",
      gateway: "MANUAL",
      asaasEnvironment: "SANDBOX",
      asaasKeyConfigured: false,
      asaasWebhookConfigured: false,
    });
  });

  it("switches gateway and environment", async () => {
    await setPaymentGateway({
      organizationId: "org",
      gateway: "ASAAS",
      asaasEnvironment: "PRODUCTION",
    });
    const settings = await fetchPaymentSettings("org");
    expect(settings.gateway).toBe("ASAAS");
    expect(settings.asaasEnvironment).toBe("PRODUCTION");
    expect(settings.updatedAt).not.toBeNull();
  });

  it("rejects unknown gateways", async () => {
    await expect(
      setPaymentGateway({
        organizationId: "org",
        gateway: "OUTRO" as never,
        asaasEnvironment: "SANDBOX",
      }),
    ).rejects.toThrow("Escolha Asaas ou Manual.");
  });

  it("marks the key and webhook as configured and never returns the secrets", async () => {
    await storeAsaasCredentials({ organizationId: "org", apiKey: FAKE_KEY });
    let settings = await fetchPaymentSettings("org");
    expect(settings.asaasKeyConfigured).toBe(true);
    expect(settings.asaasWebhookConfigured).toBe(false);

    await storeAsaasCredentials({
      organizationId: "org",
      apiKey: FAKE_KEY,
      webhookToken: FAKE_TOKEN,
    });
    settings = await fetchPaymentSettings("org");
    expect(settings.asaasWebhookConfigured).toBe(true);
    const serialized = JSON.stringify(settings);
    expect(serialized).not.toContain(FAKE_KEY);
    expect(serialized).not.toContain(FAKE_TOKEN);
  });

  it("refuses an invalid key before calling the backend", async () => {
    await expect(storeAsaasCredentials({ organizationId: "org", apiKey: "" })).rejects.toThrow(
      "Cole a chave de API do Asaas.",
    );
    expect((await fetchPaymentSettings("org")).asaasKeyConfigured).toBe(false);
  });
});
