import { describe, expect, it } from "vitest";
import { getPortalDemoState } from "../src/pages/PortalPage";

describe("portal fake access states", () => {
  it("keeps the first access state explicit", () => {
    expect(getPortalDemoState("primeiro-acesso")).toBe("first-access");
  });

  it("exposes expired sessions and denied permissions as separate states", () => {
    expect(getPortalDemoState("sessao-expirada")).toBe("expired");
    expect(getPortalDemoState("permissao-negada")).toBe("denied");
  });

  it("does not infer a state from an unknown or missing value", () => {
    expect(getPortalDemoState(null)).toBe("ready");
    expect(getPortalDemoState("success")).toBe("ready");
  });
});
