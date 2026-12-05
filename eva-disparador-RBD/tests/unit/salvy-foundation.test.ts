import { describe, expect, it } from "vitest";
import {
  createFakeSalvyHealthClient,
  toSalvyFoundationStatus,
} from "../../supabase/functions/_shared/salvyFoundation";

describe("Salvy fail-closed foundation", () => {
  it("returns a fake health result without attempting provider network", async () => {
    await expect(
      createFakeSalvyHealthClient("degraded", "fake_fixture_degraded").check(),
    ).resolves.toEqual({
      result: "degraded",
      detailCode: "fake_fixture_degraded",
      providerNetworkAttempted: false,
    });
  });

  it("rejects non-redacted fake health details", () => {
    expect(() => createFakeSalvyHealthClient("healthy", "contains a space")).toThrow(
      "invalid_fake_health_detail_code",
    );
  });

  it("keeps the provider client and network blocked in every prepared state", () => {
    expect(toSalvyFoundationStatus("disabled")).toMatchObject({
      providerClientEnabled: false,
      killSwitchEngaged: true,
      providerNetworkAllowed: false,
    });
    expect(toSalvyFoundationStatus("fake_ready", false)).toMatchObject({
      state: "fake_ready",
      fakeHealthEnabled: false,
      providerClientEnabled: false,
      providerNetworkAllowed: false,
    });
  });
});
