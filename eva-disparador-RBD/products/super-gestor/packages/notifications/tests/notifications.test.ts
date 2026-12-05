import { describe, expect, it } from "vitest";
import { FakeNotificationProvider, renderNotificationTemplate } from "../src/index.js";

describe("notifications", () => {
  it("renders strict templates", () => {
    expect(renderNotificationTemplate("Olá {{customer.name}}", { customer: { name: "Ana" } })).toBe(
      "Olá Ana",
    );
  });
  it("is idempotent", async () => {
    const provider = new FakeNotificationProvider();
    const input = {
      idempotencyKey: "1",
      tenantId: "t",
      templateCode: "OTP",
      recipient: { referenceId: "r", destination: "***1234", channel: "SMS" as const },
      message: { text: "123456" },
      metadata: {},
    };
    expect((await provider.send(input)).externalId).toBe((await provider.send(input)).externalId);
  });
});
