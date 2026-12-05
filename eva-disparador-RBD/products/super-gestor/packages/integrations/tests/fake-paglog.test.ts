import { describe, expect, it } from "vitest";
import { FakePaglogProvider } from "../src/fake-paglog.js";

describe("FakePaglogProvider", () => {
  it("é idempotente e valida split", async () => {
    const provider = new FakePaglogProvider();
    const input = {
      idempotencyKey: "charge-1",
      customerId: "00000000-0000-4000-8000-000000000001",
      amountCents: 10_000n,
      method: "PIX" as const,
      dueDate: "2026-10-10",
      allocations: [
        {
          recipientCode: "LUTO",
          productCode: "FUNERAL" as const,
          amountCents: 10_000n,
          ruleVersion: 1,
        },
      ],
      metadata: {},
    };

    const first = await provider.createCharge(input);
    const second = await provider.createCharge(input);
    expect(first.externalId).toBe(second.externalId);
    expect(first.pixCopyPaste).toBeTruthy();
  });

  it("rejeita split inconsistente", async () => {
    const provider = new FakePaglogProvider();
    await expect(
      provider.createCharge({
        idempotencyKey: "bad",
        customerId: "00000000-0000-4000-8000-000000000001",
        amountCents: 10_000n,
        method: "PIX",
        dueDate: "2026-10-10",
        allocations: [
          {
            recipientCode: "LUTO",
            productCode: "FUNERAL",
            amountCents: 9_999n,
            ruleVersion: 1,
          },
        ],
        metadata: {},
      }),
    ).rejects.toThrow();
  });
});
