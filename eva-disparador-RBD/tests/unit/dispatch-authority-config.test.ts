import { describe, expect, it } from "vitest";
import { loadDispatchAuthorityRuntimeConfig } from "../../workers/eva-queue/src/dispatch-authority-config";

describe("dispatch authority runtime config", () => {
  it("stays disabled when feature flag is off", () => {
    expect(
      loadDispatchAuthorityRuntimeConfig({
        EVA_DISPATCH_AUTHORITY_ENABLED: "false",
        EVA_DISPATCH_CONSUMER_KEY: "legacy",
        EVA_DISPATCH_GENERATION: "4",
      }),
    ).toEqual({ enabled: false, consumerKey: null, generation: null });
  });

  it("fails closed when enabled without a complete fence", () => {
    expect(() =>
      loadDispatchAuthorityRuntimeConfig({
        EVA_DISPATCH_AUTHORITY_ENABLED: "true",
        EVA_DISPATCH_CONSUMER_KEY: "eva-queue",
      }),
    ).toThrow("dispatch_authority_enabled_without_complete_fence");
  });
});
