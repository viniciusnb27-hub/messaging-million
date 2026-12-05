import { secp256k1 } from "https://esm.sh/@noble/curves@2.0.1/secp256k1.js";
import { BankingError } from "./banking-provider.ts";

// Assinatura da Stark: ECDSA secp256k1 com SHA-256, em DER e base64, nos dois sentidos (pedido
// assinado por nós e webhook assinado por ela). WebCrypto não tem essa curva, e @noble/curves é a
// implementação auditada usada aqui: nenhuma conta de curva é escrita neste repositório.
//
// A chave privada só existe dentro do fechamento devolvido por createStarkSigner. Nenhuma mensagem
// de erro leva chave, PEM ou assinatura.

/** SubjectPublicKeyInfo de uma chave secp256k1 sem compressão, até antes do ponto. */
const SPKI_PREFIX = Uint8Array.from([
  0x30, 0x56, 0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x05, 0x2b,
  0x81, 0x04, 0x00, 0x0a, 0x03, 0x42, 0x00,
]);
const SECP256K1_OID = Uint8Array.from([0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x0a]);
const SEC1_VERSION = Uint8Array.from([0x02, 0x01, 0x01, 0x04, 0x20]);
const SECRET_LENGTH = 32;
const POINT_LENGTH = 65;

export class StarkKeyFormatError extends BankingError {}

function pemBytes(pem: string, label: string): Uint8Array {
  const start = `-----BEGIN ${label}-----`;
  const end = `-----END ${label}-----`;
  // Segredo gravado em uma linha só costuma chegar com a quebra escapada.
  const text = pem.replace(/\\n/g, "\n");
  const from = text.indexOf(start);
  const to = text.indexOf(end);
  if (from < 0 || to < from) throw new StarkKeyFormatError(`Chave da Stark sem bloco ${label}.`);
  try {
    const body = text.slice(from + start.length, to).replace(/\s/g, "");
    return Uint8Array.from(atob(body), (character) => character.charCodeAt(0));
  } catch {
    throw new StarkKeyFormatError("Chave da Stark com base64 inválido.");
  }
}

const startsWith = (bytes: Uint8Array, prefix: Uint8Array, offset = 0): boolean =>
  prefix.every((byte, index) => bytes[offset + index] === byte);

/** SEC1: SEQUENCE { INTEGER 1, OCTET STRING segredo, [0] curva, ... }, como o SDK gera. */
function secretFromPem(pem: string): Uint8Array {
  const der = pemBytes(pem, "EC PRIVATE KEY");
  const header = der[1] === 0x81 ? 3 : 2;
  const secretAt = header + SEC1_VERSION.length;
  const curveAt = secretAt + SECRET_LENGTH + 2;
  if (
    der[0] !== 0x30 ||
    !startsWith(der, SEC1_VERSION, header) ||
    der[curveAt - 2] !== 0xa0 ||
    !startsWith(der, SECP256K1_OID, curveAt)
  ) {
    throw new StarkKeyFormatError("Chave privada da Stark fora do formato secp256k1.");
  }
  return der.slice(secretAt, secretAt + SECRET_LENGTH);
}

/** O ponto sem compressão, como a curva recebe. */
export function starkPublicKeyFromPem(pem: string): Uint8Array {
  const der = pemBytes(pem, "PUBLIC KEY");
  if (der.length !== SPKI_PREFIX.length + POINT_LENGTH || !startsWith(der, SPKI_PREFIX)) {
    throw new StarkKeyFormatError("Chave pública da Stark fora do formato secp256k1.");
  }
  return der.slice(SPKI_PREFIX.length);
}

export type StarkSigner = (message: string) => string;

/** Valida a chave agora: quem abre a conexão descobre o erro antes de qualquer envio. */
export function createStarkSigner(privateKeyPem: string): StarkSigner {
  const secret = secretFromPem(privateKeyPem);
  return (message) => {
    const bytes = new TextEncoder().encode(message);
    const signature = secp256k1.sign(bytes, secret, { format: "der", prehash: true });
    return btoa(String.fromCharCode(...signature));
  };
}

/**
 * Confere sobre os bytes exatos recebidos. `lowS: false` porque a verificação do SDK oficial não
 * exige S baixo; a variante maleável assina o mesmo corpo e cai na mesma deduplicação.
 */
export function verifyStarkDigest(
  content: Uint8Array,
  signatureBase64: string,
  publicKey: Uint8Array,
): boolean {
  try {
    const signature = Uint8Array.from(atob(signatureBase64), (item) => item.charCodeAt(0));
    return secp256k1.verify(signature, content, publicKey, {
      format: "der",
      prehash: true,
      lowS: false,
    });
  } catch {
    return false;
  }
}
