/** Shared Deno-compatible guard for the inbound Notion webhook boundary. */

import { hmacSha256Hex, timingSafeEqualText } from "./hash.ts";

export const isRecentNotionWebhookTimestamp = (timestamp: string, now = Date.now()): boolean => {
  const seconds = Number(timestamp);
  return Number.isFinite(seconds) && Math.abs(now - seconds * 1000) <= 300_000;
};

export const verifyNotionWebhookSignature = async (input: {
  timestamp: string;
  rawBody: string;
  signature: string;
  secret: string | undefined;
}): Promise<boolean> => {
  if (!input.secret?.trim() || !isRecentNotionWebhookTimestamp(input.timestamp)) return false;
  const signature = input.signature.replace(/^sha256=/i, "").toLowerCase();
  if (!/^[a-f0-9]{64}$/.test(signature)) return false;
  const expected = await hmacSha256Hex(input.secret, `${input.timestamp}.${input.rawBody}`);
  return timingSafeEqualText(signature, expected);
};
