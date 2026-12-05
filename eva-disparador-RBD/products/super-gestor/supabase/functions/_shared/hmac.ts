function toHex(bytes: ArrayBuffer): string {
  return Array.from(new Uint8Array(bytes))
    .map((value) => value.toString(16).padStart(2, "0"))
    .join("");
}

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
  return toHex(signature);
}

export function constantTimeEqual(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let diff = 0;
  for (let index = 0; index < left.length; index += 1) {
    diff |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return diff === 0;
}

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
