// Hash e HMAC em hexadecimal minúsculo (SHA-256). Fonte única: antes cada Edge
// carregava a sua própria cópia destas funções, todas com o mesmo resultado.

const encoder = new TextEncoder();

/** Bytes em hexadecimal minúsculo, dois dígitos por byte. */
export function bytesToHex(bytes: ArrayBuffer | Uint8Array): string {
  const view = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  return Array.from(view, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/** SHA-256 do texto (UTF-8), em hexadecimal minúsculo. */
export async function sha256Hex(value: string): Promise<string> {
  return bytesToHex(await crypto.subtle.digest("SHA-256", encoder.encode(value)));
}

/** HMAC-SHA-256 da mensagem (UTF-8) com o segredo (UTF-8), em hexadecimal minúsculo. */
export async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return bytesToHex(await crypto.subtle.sign("HMAC", key, encoder.encode(message)));
}

/**
 * Igualdade de textos em tempo constante: não retorna cedo no primeiro byte
 * diferente. Resultado idêntico a `a === b`; o tamanho não é tratado como
 * segredo (diferença de tamanho entra no `diff`, sem curto-circuito).
 */
export function timingSafeEqualText(a: string, b: string): boolean {
  let diff = a.length ^ b.length;
  const length = Math.max(a.length, b.length);
  for (let index = 0; index < length; index += 1) {
    diff |= (a.charCodeAt(index) || 0) ^ (b.charCodeAt(index) || 0);
  }
  return diff === 0;
}
