import { afterEach, describe, expect, it, vi } from "vitest";
import {
  asaasApiBaseUrl,
  asaasEnvironment,
  isAsaasPaymentHost,
} from "../../supabase/functions/_shared/asaas-environment.ts";
import { normalizeAsaasPaymentEvent } from "../../supabase/functions/_shared/asaas-payment-event.ts";

function installEnv(value: string | undefined) {
  vi.stubGlobal("Deno", {
    env: { get: (name: string) => (name === "EVA_ASAAS_ENVIRONMENT" ? value : undefined) },
  });
}

afterEach(() => vi.unstubAllGlobals());

describe("Asaas environment", () => {
  it("keeps the production API when the variable is absent, empty or production", () => {
    for (const value of [undefined, "", "production"]) {
      installEnv(value);
      expect(asaasEnvironment()).toBe("production");
      expect(asaasApiBaseUrl()).toBe("https://api.asaas.com/v3");
    }
  });

  it("uses the production API when Deno is not available", () => {
    expect(asaasApiBaseUrl()).toBe("https://api.asaas.com/v3");
  });

  it("points sandbox to the Asaas sandbox API", () => {
    installEnv("sandbox");
    expect(asaasEnvironment()).toBe("sandbox");
    expect(asaasApiBaseUrl()).toBe("https://api-sandbox.asaas.com/v3");
  });

  it("fails closed on any other value", () => {
    for (const value of ["Sandbox", "prod", "live", " sandbox"]) {
      installEnv(value);
      expect(() => asaasApiBaseUrl()).toThrow("asaas_environment_invalid");
      expect(() => isAsaasPaymentHost("www.asaas.com")).toThrow("asaas_environment_invalid");
    }
  });

  it("accepts payment links only from the hosts of the configured environment", () => {
    expect(isAsaasPaymentHost("www.asaas.com", "production")).toBe(true);
    expect(isAsaasPaymentHost("asaas.com", "production")).toBe(true);
    expect(isAsaasPaymentHost("sandbox.asaas.com", "production")).toBe(false);
    expect(isAsaasPaymentHost("sandbox.asaas.com", "sandbox")).toBe(true);
    expect(isAsaasPaymentHost("www.asaas.com", "sandbox")).toBe(false);
    expect(isAsaasPaymentHost("evil.asaas.com.example", "sandbox")).toBe(false);
  });
});

describe("Asaas webhook payment link by environment", () => {
  const event = (invoiceUrl: string) => ({
    id: "evt_1",
    event: "PAYMENT_CREATED",
    payment: {
      id: "pay_1",
      status: "PENDING",
      value: 39.9,
      subscription: "sub_1",
      invoiceUrl,
    },
  });

  it("accepts the sandbox invoice host only under sandbox", () => {
    installEnv("sandbox");
    expect(normalizeAsaasPaymentEvent(event("https://sandbox.asaas.com/i/pay_1")).paymentUrl).toBe(
      "https://sandbox.asaas.com/i/pay_1",
    );
    expect(() => normalizeAsaasPaymentEvent(event("https://www.asaas.com/i/pay_1"))).toThrow();
    installEnv("production");
    expect(() => normalizeAsaasPaymentEvent(event("https://sandbox.asaas.com/i/pay_1"))).toThrow();
    expect(normalizeAsaasPaymentEvent(event("https://www.asaas.com/i/pay_1")).paymentUrl).toBe(
      "https://www.asaas.com/i/pay_1",
    );
  });
});
