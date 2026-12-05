// Mesma forma de `secp256k1` do @noble/curves, sobre node:crypto. O vitest não baixa a URL do
// esm.sh: os testes usam este substituto, que faz ECDSA secp256k1 de verdade, com SHA-256 e DER.
import { createPrivateKey, createPublicKey, sign, verify } from "node:crypto";

const SEC1_HEAD = Buffer.from("302e0201010420", "hex");
const SEC1_TAIL = Buffer.from("a00706052b8104000a", "hex");
const SPKI_HEAD = Buffer.from("3056301006072a8648ce3d020106052b8104000a034200", "hex");

export const secp256k1 = {
  sign(message: Uint8Array, secret: Uint8Array): Uint8Array {
    const der = Buffer.concat([SEC1_HEAD, secret, SEC1_TAIL]);
    return new Uint8Array(
      sign("sha256", message, createPrivateKey({ key: der, format: "der", type: "sec1" })),
    );
  },
  verify(signature: Uint8Array, message: Uint8Array, point: Uint8Array): boolean {
    const der = Buffer.concat([SPKI_HEAD, point]);
    return verify(
      "sha256",
      message,
      createPublicKey({ key: der, format: "der", type: "spki" }),
      signature,
    );
  },
};
