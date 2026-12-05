export function resolveSalvyWebhookResourceId(payload: unknown): string | null {
  if (!payload || typeof payload !== "object" || Array.isArray(payload)) return null;
  const value = payload as Record<string, unknown>;
  const data =
    value.data && typeof value.data === "object" && !Array.isArray(value.data)
      ? (value.data as Record<string, unknown>)
      : null;
  for (const candidate of [
    value.virtualPhoneAccountId,
    value.phoneAccountId,
    data?.virtualPhoneAccountId,
    data?.phoneAccountId,
    data?.id,
  ]) {
    if (typeof candidate === "string" && candidate.trim()) return candidate.trim();
  }
  return null;
}
