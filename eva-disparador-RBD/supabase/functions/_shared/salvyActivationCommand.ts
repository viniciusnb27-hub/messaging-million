export type SalvyActivationRuntimeGate =
  | { allowed: true; externalEffects: false; providerNetworkAttempted: false }
  | {
      allowed: false;
      code: "external_effect_disabled";
      externalEffects: false;
      providerNetworkAttempted: false;
    };

/**
 * A second, process-level brake for the command endpoint. Database policy is
 * still authoritative, but a missing/misconfigured runtime environment must
 * never be interpreted as authority to start a provider flow.
 */
export function evaluateSalvyActivationRuntimeGate(
  env: Record<string, string | undefined>,
): SalvyActivationRuntimeGate {
  const explicitlyEnabled = env.EXTERNAL_EFFECTS === "true" && env.EVA_EXTERNAL_EFFECTS === "true";
  if (!explicitlyEnabled) {
    return {
      allowed: false,
      code: "external_effect_disabled",
      externalEffects: false,
      providerNetworkAttempted: false,
    };
  }
  return { allowed: true, externalEffects: false, providerNetworkAttempted: false };
}
