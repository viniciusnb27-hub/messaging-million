// CPF de pessoa (people): resumo com segredo e cópia cifrada (frente L17).
//
// - Resumo: sha256("<pepper>:identifier:<cpf>"), o mesmo cálculo da
//   celomar-import, da asset-operations e da busca da segunda via
//   (public-payment-portal). Sem o pepper o resumo não bate e a família não é
//   encontrada.
// - Cópia cifrada: encryptJson({ identifier, identifierType: "CPF" }) com a
//   GESTOR_DATA_ENCRYPTION_KEY, no mesmo formato de counterparties.encrypted_private_data
//   que o Asaas (payment-gateway.ts) já sabe ler.
// - Pepper: GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER e, na falta dele, a
//   GESTOR_DATA_ENCRYPTION_KEY, igual às outras funções.
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { decryptJson, encryptJson, sha256 } from "./crypto.ts";

type EnvLike = { get(name: string): string | undefined };

export const CPF_REVEAL_PURPOSES = ["ASAAS_CUSTOMER", "LSX_LIFE_ACTIVATION"] as const;
export type CpfRevealPurpose = (typeof CPF_REVEAL_PURPOSES)[number];

export type CpfSecrets = { encryptionKey: string; pepper: string };

export function cpfSecretsFrom(env: EnvLike): CpfSecrets {
  const encryptionKey = env.get("GESTOR_DATA_ENCRYPTION_KEY");
  if (!encryptionKey) throw new Error("Chave de criptografia não configurada.");
  const pepper = env.get("GESTOR_PUBLIC_PAYMENT_SECURITY_PEPPER") ?? encryptionKey;
  return { encryptionKey, pepper };
}

export const cpfDigits = (value: string) => value.replace(/\D/g, "");

export function cpfIdentifierHash(cpf: string, pepper: string): Promise<string> {
  return sha256(`${pepper}:identifier:${cpfDigits(cpf)}`);
}

export type ProtectedCpf = { cpfHash: string; cpfCiphertext: string; cpfLast4: string };

export async function protectCpf(cpf: string, secrets: CpfSecrets): Promise<ProtectedCpf> {
  const digits = cpfDigits(cpf);
  if (digits.length !== 11) throw new Error("CPF inválido.");
  return {
    cpfHash: await cpfIdentifierHash(digits, secrets.pepper),
    cpfCiphertext: await encryptJson(
      { identifier: digits, identifierType: "CPF" },
      secrets.encryptionKey,
    ),
    cpfLast4: digits.slice(-4),
  };
}

export async function decryptCpf(ciphertext: string, encryptionKey: string): Promise<string> {
  const decoded = await decryptJson(ciphertext, encryptionKey);
  const digits = cpfDigits(String(decoded.identifier ?? ""));
  if (digits.length !== 11) throw new Error("Cópia cifrada sem CPF válido.");
  return digits;
}

type RpcClientLike = {
  rpc(name: string, args: Record<string, unknown>): PromiseLike<{ data: unknown; error: unknown }>;
};

/**
 * Decifra o CPF de uma pessoa para uso interno (criar cliente no Asaas,
 * ativar vida na LSX/MobiMedical). Só com o cliente service_role: a função
 * gestor.reveal_person_cpf_ciphertext não aceita outro papel e grava cada
 * leitura em audit_logs (finalidade, pessoa e request id; nunca o CPF).
 * Nunca devolva o resultado ao navegador nem grave em log.
 */
export async function revealPersonCpf(
  serviceClient: RpcClientLike,
  input: {
    organizationId: string;
    personId: string;
    purpose: CpfRevealPurpose;
    requestId?: string;
  },
  encryptionKey: string,
): Promise<string> {
  if (!CPF_REVEAL_PURPOSES.includes(input.purpose)) throw new Error("Finalidade inválida.");
  const { data, error } = await serviceClient.rpc("reveal_person_cpf_ciphertext", {
    target_organization_id: input.organizationId,
    target_person_id: input.personId,
    purpose: input.purpose,
    request_id: input.requestId ?? null,
  });
  if (error || typeof data !== "string" || !data) {
    throw new Error("CPF cifrado não encontrado para esta pessoa.");
  }
  return decryptCpf(data, encryptionKey);
}
