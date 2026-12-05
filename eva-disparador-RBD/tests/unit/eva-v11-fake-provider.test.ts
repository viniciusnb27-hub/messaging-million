import { describe, expect, it } from "vitest";
import { createFakeProvider } from "../../workers/eva-queue/src/providers/fake-provider";

describe("EVA V11 fake provider", () => {
  it("confirms deterministic success without external effects", async () => {
    const provider = createFakeProvider({ mode: "success" });
    const result = await provider.sendText({ sequence: 1, destinationRef: "lead-1" });
    expect(result).toMatchObject({ outcome: "confirmed", category: "ok", confirmed: true });
    expect(result.messageId).toContain("fake-1-lead-1");
  });

  it("models rate limits as rejected rather than unknown delivery", async () => {
    const provider = createFakeProvider({ mode: "rate_limit" });
    await expect(provider.sendText({ sequence: 1, destinationRef: "lead" })).resolves.toMatchObject(
      {
        outcome: "rejected",
        category: "rate_limit",
        confirmed: false,
      },
    );
  });

  it("models timeouts and unavailability as unknown delivery", async () => {
    const timeout = createFakeProvider({ mode: "timeout" });
    const unavailable = createFakeProvider({ mode: "unavailable" });
    await expect(timeout.sendText({ sequence: 1, destinationRef: "lead" })).resolves.toMatchObject({
      outcome: "unknown",
    });
    await expect(
      unavailable.sendText({ sequence: 1, destinationRef: "lead" }),
    ).resolves.toMatchObject({ outcome: "unknown" });
  });

  it("supports deterministic mixed failures", async () => {
    const provider = createFakeProvider({
      mode: "mixed",
      rateLimitEvery: 2,
      timeoutEvery: 3,
      unavailableEvery: 5,
      unknownEvery: 7,
    });
    expect((await provider.sendText({ sequence: 1, destinationRef: "a" })).outcome).toBe(
      "confirmed",
    );
    expect((await provider.sendText({ sequence: 2, destinationRef: "b" })).category).toBe(
      "rate_limit",
    );
    expect((await provider.sendText({ sequence: 3, destinationRef: "c" })).category).toBe(
      "timeout",
    );
    expect((await provider.sendText({ sequence: 5, destinationRef: "d" })).category).toBe(
      "unavailable",
    );
    expect((await provider.sendText({ sequence: 7, destinationRef: "e" })).category).toBe(
      "unknown",
    );
  });
});
