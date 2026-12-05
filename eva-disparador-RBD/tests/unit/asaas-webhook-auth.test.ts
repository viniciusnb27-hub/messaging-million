import { afterEach, describe, expect, it, vi } from "vitest";
import {
  authenticateAsaasWebhook,
  resolveSingleProductionAsaasConnection,
} from "../../supabase/functions/_shared/asaas-webhook-auth.ts";

const environment = "sandbox";
const first = {
  token: "fixture-token-a",
  empresaId: "11111111-1111-4111-8111-111111111111",
  accountRef: "fixture-account-a",
  environment,
  enabled: true,
};
const second = {
  token: "fixture-token-b",
  empresaId: "22222222-2222-4222-8222-222222222222",
  accountRef: "fixture-account-b",
  environment,
  enabled: true,
};

function installEnv(overrides: Record<string, string | undefined> = {}) {
  const values: Record<string, string | undefined> = {
    EVA_ASAAS_ENVIRONMENT: environment,
    EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([first, second]),
    ...overrides,
  };
  vi.stubGlobal("Deno", { env: { get: (name: string) => values[name] } });
}

const request = (token?: string) =>
  new Request("https://unit.invalid", { headers: token ? { "asaas-access-token": token } : {} });

afterEach(() => vi.unstubAllGlobals());

describe("Asaas webhook server-secret authentication", () => {
  it("maps only the configured token to its verified tenant and account", async () => {
    installEnv();
    await expect(authenticateAsaasWebhook(request(first.token))).resolves.toEqual({
      empresaId: first.empresaId,
      accountRef: first.accountRef,
    });
  });

  it("denies absent, unknown, disabled, and environment-mismatched credentials", async () => {
    installEnv();
    await expect(authenticateAsaasWebhook(request())).resolves.toBeNull();
    await expect(authenticateAsaasWebhook(request("unknown-fixture-token"))).resolves.toBeNull();
    installEnv({ EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([{ ...first, enabled: false }]) });
    await expect(authenticateAsaasWebhook(request(first.token))).resolves.toBeNull();
    installEnv({
      EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([{ ...first, environment: "production" }]),
    });
    await expect(authenticateAsaasWebhook(request(first.token))).resolves.toBeNull();
  });

  it.each([
    ["token", { ...second, token: first.token }],
    ["account", { ...second, accountRef: first.accountRef }],
    ["empresa", { ...second, empresaId: first.empresaId }],
  ])("rejects an ambiguous duplicate %s mapping", async (_kind, duplicate) => {
    installEnv({ EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([first, duplicate]) });
    await expect(authenticateAsaasWebhook(request(first.token))).resolves.toBeNull();
  });

  it("accepts an Asaas-generated token longer than 255 characters", async () => {
    const long = { ...first, token: `$aact_${"x".repeat(600)}` };
    installEnv({ EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([long, second]) });
    await expect(authenticateAsaasWebhook(request(long.token))).resolves.toEqual({
      empresaId: first.empresaId,
      accountRef: first.accountRef,
    });
  });

  it("logs why the configuration was refused without the token value", async () => {
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const tooLong = "y".repeat(1025);
    installEnv({ EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([{ ...first, token: tooLong }]) });
    await expect(authenticateAsaasWebhook(request(first.token))).rejects.toThrow(
      "asaas_webhook_auth_unavailable",
    );
    expect(error).toHaveBeenCalledTimes(1);
    const logged = String(error.mock.calls[0][0]);
    expect(JSON.parse(logged)).toEqual({
      event: "asaas_webhook_config_invalid",
      reason: "entry_token",
      tokenLength: 1025,
    });
    expect(logged).not.toContain(tooLong);
    error.mockRestore();
  });

  it("fails closed when runtime configuration is malformed or inactive", async () => {
    installEnv({ EVA_ASAAS_ENVIRONMENT: "SANDBOX" });
    await expect(authenticateAsaasWebhook(request(first.token))).rejects.toThrow(
      "asaas_webhook_auth_unavailable",
    );
    installEnv({ EVA_ASAAS_WEBHOOK_CONNECTIONS: "not-json" });
    await expect(authenticateAsaasWebhook(request(first.token))).rejects.toThrow(
      "asaas_webhook_auth_unavailable",
    );
  });

  // Checkout, inbox worker and balance read use the single enabled connection of
  // the configured environment, so homologation (sandbox) can run a PIX end to end.
  it("resolves the single enabled connection of the configured environment only", () => {
    installEnv({
      EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([first, { ...second, enabled: false }]),
    });
    expect(resolveSingleProductionAsaasConnection(first.empresaId)).toEqual({
      empresaId: first.empresaId,
      accountRef: first.accountRef,
    });
    expect(resolveSingleProductionAsaasConnection(second.empresaId)).toBeNull();
    installEnv({
      EVA_ASAAS_ENVIRONMENT: "production",
      EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([
        first,
        { ...second, environment: "production" },
      ]),
    });
    expect(resolveSingleProductionAsaasConnection(first.empresaId)).toBeNull();
    expect(resolveSingleProductionAsaasConnection(second.empresaId)).toEqual({
      empresaId: second.empresaId,
      accountRef: second.accountRef,
    });
    installEnv();
    expect(resolveSingleProductionAsaasConnection(first.empresaId)).toBeNull();
  });
});
