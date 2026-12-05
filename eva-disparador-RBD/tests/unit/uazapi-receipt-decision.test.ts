import { describe, expect, it } from "vitest";
import { receiptDecisionFromMessage } from "../../supabase/functions/_shared/outbound-receipt";

type Outbox = { deviceId: string; providerMessageId: string; status: string };

function applyFakeReceipt(
  outbox: Outbox,
  input: { deviceId: string; providerMessageId: string; status: unknown },
) {
  const decision = receiptDecisionFromMessage({ status: input.status });
  if (
    !decision ||
    outbox.deviceId !== input.deviceId ||
    outbox.providerMessageId !== input.providerMessageId ||
    !(decision.allowedCurrentStatuses as readonly string[]).includes(outbox.status)
  )
    return outbox;
  return { ...outbox, status: decision.status };
}

describe("UAZAPI receipt decision", () => {
  it("permits accepted to delivered and then delivered to read", () => {
    const accepted = { deviceId: "device-a", providerMessageId: "provider-1", status: "accepted" };
    const delivered = applyFakeReceipt(accepted, {
      deviceId: "device-a",
      providerMessageId: "provider-1",
      status: "delivered",
    });
    expect(delivered.status).toBe("delivered");
    expect(
      applyFakeReceipt(delivered, {
        deviceId: "device-a",
        providerMessageId: "provider-1",
        status: "read",
      }).status,
    ).toBe("read");
  });

  it("rejects duplicate and reordered receipts without mutating state", () => {
    const delivered = {
      deviceId: "device-a",
      providerMessageId: "provider-1",
      status: "delivered",
    };
    expect(
      applyFakeReceipt(delivered, {
        deviceId: "device-a",
        providerMessageId: "provider-1",
        status: "delivered",
      }),
    ).toEqual(delivered);
    expect(
      applyFakeReceipt(delivered, {
        deviceId: "device-a",
        providerMessageId: "provider-1",
        status: "accepted",
      }),
    ).toEqual(delivered);
  });

  it("rejects an unknown or mismatched device/provider target without mutation", () => {
    const accepted = { deviceId: "device-a", providerMessageId: "provider-1", status: "accepted" };
    expect(
      applyFakeReceipt(accepted, {
        deviceId: "device-b",
        providerMessageId: "provider-1",
        status: "delivered",
      }),
    ).toEqual(accepted);
    expect(
      applyFakeReceipt(accepted, {
        deviceId: "device-a",
        providerMessageId: "provider-2",
        status: "delivered",
      }),
    ).toEqual(accepted);
    expect(
      applyFakeReceipt(accepted, {
        deviceId: "device-a",
        providerMessageId: "provider-1",
        status: "unknown",
      }),
    ).toEqual(accepted);
  });
});
