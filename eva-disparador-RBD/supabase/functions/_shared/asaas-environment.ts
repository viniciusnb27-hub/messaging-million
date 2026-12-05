// Single source for the Asaas environment used by Eva's edge adapters.
// EVA_ASAAS_ENVIRONMENT=sandbox points every adapter at the Asaas sandbox
// (homologation). Absent or "production" keeps the production API. Any other
// value fails closed before a request is built, so a typo never reaches a
// provider with an unexpected base URL.

export type AsaasEnvironment = "sandbox" | "production";

const API_BASE_URL: Record<AsaasEnvironment, string> = {
  production: "https://api.asaas.com/v3",
  sandbox: "https://api-sandbox.asaas.com/v3",
};

// Hosts of payment links (invoiceUrl) Asaas returns in each environment.
const PAYMENT_HOSTS: Record<AsaasEnvironment, readonly string[]> = {
  production: ["asaas.com", "www.asaas.com"],
  sandbox: ["sandbox.asaas.com"],
};

type DenoEnv = { env?: { get(name: string): string | undefined } };

function configuredValue(): string | undefined {
  return (globalThis as unknown as { Deno?: DenoEnv }).Deno?.env?.get("EVA_ASAAS_ENVIRONMENT");
}

export function asaasEnvironment(value: string | undefined = configuredValue()): AsaasEnvironment {
  if (value === undefined || value === "" || value === "production") return "production";
  if (value === "sandbox") return "sandbox";
  throw new Error("asaas_environment_invalid");
}

export function asaasApiBaseUrl(environment: AsaasEnvironment = asaasEnvironment()): string {
  return API_BASE_URL[environment];
}

/** Payment links are accepted only from the hosts of the configured environment. */
export function isAsaasPaymentHost(
  hostname: string,
  environment: AsaasEnvironment = asaasEnvironment(),
): boolean {
  return PAYMENT_HOSTS[environment].includes(hostname);
}
