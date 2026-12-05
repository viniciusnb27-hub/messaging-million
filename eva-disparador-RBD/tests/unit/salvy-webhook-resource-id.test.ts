import { describe, expect, it } from "vitest";
import { resolveSalvyWebhookResourceId } from "../../supabase/functions/_shared/salvyWebhook.ts";

describe("Salvy webhook resource identity", () => {
  it("accepts the official data.id event field", () => {
    expect(
      resolveSalvyWebhookResourceId({
        type: "sms.received",
        data: { id: " salvy-resource-1 " },
      }),
    ).toBe("salvy-resource-1");
  });

  it("prefers the explicit virtual phone account id when multiple aliases exist", () => {
    expect(
      resolveSalvyWebhookResourceId({
        virtualPhoneAccountId: "salvy-explicit",
        data: { id: "salvy-data-id" },
      }),
    ).toBe("salvy-explicit");
  });

  it("rejects malformed payload shapes and missing identifiers", () => {
    expect(resolveSalvyWebhookResourceId(null)).toBeNull();
    expect(resolveSalvyWebhookResourceId({ data: [] })).toBeNull();
    expect(resolveSalvyWebhookResourceId({ data: { id: "  " } })).toBeNull();
  });
});
