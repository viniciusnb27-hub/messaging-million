export type OrchestratorReadinessInput = {
  modeRaw?: string | null;
  tenantFeatureEnabled: boolean;
  tenantAllowlistConfigured: boolean;
};

export type OrchestratorReadiness = {
  mode: "off" | "shadow" | "fake";
  tenantFeatureEnabled: boolean;
  tenantAllowlistConfigured: boolean;
  eligibleForShadow: boolean;
  legacyInfluenceAllowed: false;
  externalToolsAllowed: false;
  networkAllowed: false;
  mcpRuntimeEnabled: false;
  liveModeAvailable: false;
};

export function buildOrchestratorReadiness(
  input: OrchestratorReadinessInput,
): OrchestratorReadiness {
  const raw = input.modeRaw?.trim().toLowerCase();
  const mode: OrchestratorReadiness["mode"] =
    raw === "shadow" ? "shadow" : raw === "fake" ? "fake" : "off";

  return {
    mode,
    tenantFeatureEnabled: input.tenantFeatureEnabled,
    tenantAllowlistConfigured: input.tenantAllowlistConfigured,
    eligibleForShadow:
      mode === "shadow" && input.tenantFeatureEnabled && input.tenantAllowlistConfigured,
    legacyInfluenceAllowed: false,
    externalToolsAllowed: false,
    networkAllowed: false,
    mcpRuntimeEnabled: false,
    liveModeAvailable: false,
  };
}
