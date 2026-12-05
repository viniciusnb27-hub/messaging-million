export type SalvyFoundationState = "disabled" | "fake_ready";
export type SalvyFakeHealthResult = "healthy" | "degraded" | "unavailable";

export type SalvyFoundationStatus = {
  state: SalvyFoundationState;
  fakeHealthEnabled: boolean;
  providerClientEnabled: false;
  killSwitchEngaged: true;
  providerNetworkAllowed: false;
};

export type SalvyFakeHealthClient = {
  check(): Promise<{
    result: SalvyFakeHealthResult;
    detailCode: string;
    providerNetworkAttempted: false;
  }>;
};

export function createFakeSalvyHealthClient(
  result: SalvyFakeHealthResult = "healthy",
  detailCode = "fake_health_ok",
): SalvyFakeHealthClient {
  if (!/^[a-z0-9_]{1,64}$/.test(detailCode)) {
    throw new Error("invalid_fake_health_detail_code");
  }

  return {
    async check() {
      return { result, detailCode, providerNetworkAttempted: false };
    },
  };
}

export function toSalvyFoundationStatus(
  state: SalvyFoundationState = "disabled",
  fakeHealthEnabled = true,
): SalvyFoundationStatus {
  return {
    state,
    fakeHealthEnabled,
    providerClientEnabled: false,
    killSwitchEngaged: true,
    providerNetworkAllowed: false,
  };
}
