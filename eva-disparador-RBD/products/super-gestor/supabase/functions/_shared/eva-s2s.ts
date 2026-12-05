// Assinatura das chamadas servidor a servidor do Super Gestor para a EVA.
// Contrato: C:/Users/user/ec/tools/super-gestor-eva-bridge.md (seção 1).
//
// Texto assinado (HMAC-SHA256 em hexadecimal), com "\n" entre as partes e o
// corpo exatamente como vai na requisição:
//
//   POST
//   /functions/v1/<nome-da-funcao>
//   <x-yatta-timestamp>   (segundos Unix)
//   <x-yatta-nonce>       (UUID novo a cada chamada)
//   <corpo bruto>
//
// O caminho entra na assinatura: a assinatura de uma chamada não vale na
// outra. Cada chamada tem o próprio segredo (YATTA_SG_LIVES_HMAC_SECRET para
// as vidas da telemedicina). A chave anon da EVA vai em apikey e
// Authorization porque o gateway da EVA confere o JWT.
//
// Sem imports remotos: o teste roda fora do Deno.
import { hmacSha256 } from "./hmac.ts";

export const EVA_S2S_MIN_SECRET_BYTES = 32;
export const EVA_S2S_BODY_LIMIT_BYTES = 16 * 1024;

export function evaS2SCanonical(input: {
  path: string;
  timestamp: string;
  nonce: string;
  rawBody: string;
}): string {
  return ["POST", input.path, input.timestamp, input.nonce, input.rawBody].join("\n");
}

export async function signEvaS2SRequest(input: {
  path: string;
  secret: string;
  anonKey: string;
  rawBody: string;
  nowMs?: number;
  nonce?: string;
}): Promise<Record<string, string>> {
  if (!/^\/functions\/v1\/[a-z0-9-]+$/.test(input.path)) {
    throw new Error("Caminho da chamada à EVA inválido.");
  }
  const secret = input.secret.trim();
  if (new TextEncoder().encode(secret).byteLength < EVA_S2S_MIN_SECRET_BYTES) {
    throw new Error("Segredo da chamada à EVA ausente ou curto demais.");
  }
  if (!input.anonKey.trim()) throw new Error("Chave anon da EVA ausente.");
  if (new TextEncoder().encode(input.rawBody).byteLength > EVA_S2S_BODY_LIMIT_BYTES) {
    throw new Error("Corpo da chamada à EVA acima de 16 KB.");
  }

  const timestamp = String(Math.floor((input.nowMs ?? Date.now()) / 1000));
  const nonce = input.nonce ?? crypto.randomUUID();
  const signature = await hmacSha256(
    secret,
    new TextEncoder().encode(
      evaS2SCanonical({ path: input.path, timestamp, nonce, rawBody: input.rawBody }),
    ),
  );
  return {
    apikey: input.anonKey.trim(),
    authorization: `Bearer ${input.anonKey.trim()}`,
    "content-type": "application/json",
    "x-yatta-timestamp": timestamp,
    "x-yatta-nonce": nonce,
    "x-yatta-signature": signature,
  };
}
