export type OutboundReceiptStatus = "delivered" | "read";

export type OutboundReceiptDecision = {
  status: OutboundReceiptStatus;
  timestampColumn: "delivered_at" | "read_at";
  allowedCurrentStatuses: readonly ["accepted"] | readonly ["accepted", "delivered"];
};

export function outboundReceiptStatus(value: unknown): OutboundReceiptStatus | null {
  const status = String(value ?? "")
    .trim()
    .toLowerCase();
  if (["read", "seen", "played", "4"].includes(status)) return "read";
  if (["delivered", "delivery", "3"].includes(status)) return "delivered";
  return null;
}

export function receiptDecisionFromMessage(
  message: Record<string, unknown>,
): OutboundReceiptDecision | null {
  const update = message.update;
  const nestedStatus =
    update && typeof update === "object" ? (update as Record<string, unknown>).status : undefined;
  const status = outboundReceiptStatus(
    message.status ?? message.ack ?? message.messageStatus ?? nestedStatus,
  );
  if (!status) return null;
  return status === "read"
    ? { status, timestampColumn: "read_at", allowedCurrentStatuses: ["accepted", "delivered"] }
    : { status, timestampColumn: "delivered_at", allowedCurrentStatuses: ["accepted"] };
}
