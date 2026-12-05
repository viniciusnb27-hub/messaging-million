import { bytesToHex, timingSafeEqualText } from "../hash.ts";

export async function hmacSha256(secret: string, body: Uint8Array): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const bodyCopy = new Uint8Array(body.byteLength);
  bodyCopy.set(body);
  const signature = await crypto.subtle.sign("HMAC", key, bodyCopy.buffer);
  return bytesToHex(signature);
}

export const constantTimeEqual = timingSafeEqualText;

export async function verifyHmac(input: {
  secret: string;
  body: Uint8Array;
  signature: string | null;
}): Promise<void> {
  if (!input.signature) throw new Error("Missing webhook signature.");
  const expected = await hmacSha256(input.secret, input.body);
  if (!constantTimeEqual(expected, input.signature)) {
    throw new Error("Invalid webhook signature.");
  }
}
