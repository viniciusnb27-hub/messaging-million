import { hashManualSendContent, resolveManualSendAttempt } from "@/pages/InboxPage";
import { describe, expect, it } from "vitest";

describe("Inbox manual-send retry boundary", () => {
  it("reuses a pending key after a timeout/repeated click and never retains the text", async () => {
    const contentHash = await hashManualSendContent("Mensagem de teste");
    const pending = { idempotencyKey: "a".repeat(36), contentHash };
    const retry = resolveManualSendAttempt(pending, contentHash, () => "new-key");

    expect(retry).toEqual({ blocked: false, idempotencyKey: pending.idempotencyKey });
    expect(Object.values(pending)).not.toContain("Mensagem de teste");
  });

  it("blocks a new text while the earlier intent has delivery_unknown", async () => {
    const pending = {
      idempotencyKey: "a".repeat(36),
      contentHash: await hashManualSendContent("primeira intenção"),
    };
    const changed = resolveManualSendAttempt(
      pending,
      await hashManualSendContent("texto diferente"),
      () => "must-not-be-used",
    );

    expect(changed).toEqual({ blocked: true, idempotencyKey: null });
  });
});
