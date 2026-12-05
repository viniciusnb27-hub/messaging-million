export type PendingManualSend = { idempotencyKey: string; contentHash: string };

const MANUAL_SEND_STORAGE_PREFIX = "eva:inbox:manual-send:";

export async function hashManualSendContent(content: string): Promise<string> {
  const bytes = new TextEncoder().encode(content.trim());
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function pendingManualSendStorageKey(conversationId: string) {
  return `${MANUAL_SEND_STORAGE_PREFIX}${conversationId}`;
}

export function readPendingManualSend(conversationId: string): PendingManualSend | null {
  try {
    const stored = sessionStorage.getItem(pendingManualSendStorageKey(conversationId));
    if (!stored) return null;
    const parsed = JSON.parse(stored) as Partial<PendingManualSend>;
    return typeof parsed.idempotencyKey === "string" && typeof parsed.contentHash === "string"
      ? { idempotencyKey: parsed.idempotencyKey, contentHash: parsed.contentHash }
      : null;
  } catch {
    return null;
  }
}

export function persistPendingManualSend(conversationId: string, pending: PendingManualSend) {
  sessionStorage.setItem(pendingManualSendStorageKey(conversationId), JSON.stringify(pending));
}

export function clearPendingManualSend(conversationId: string) {
  sessionStorage.removeItem(pendingManualSendStorageKey(conversationId));
}

export function resolveManualSendAttempt(
  pending: PendingManualSend | null,
  contentHash: string,
  newIdempotencyKey: () => string,
): { blocked: boolean; idempotencyKey: string | null } {
  if (pending && pending.contentHash !== contentHash)
    return { blocked: true, idempotencyKey: null };
  return { blocked: false, idempotencyKey: pending?.idempotencyKey ?? newIdempotencyKey() };
}
