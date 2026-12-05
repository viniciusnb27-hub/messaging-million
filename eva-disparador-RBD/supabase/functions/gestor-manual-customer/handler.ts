// Cadastro manual de família (titular, dependentes, contatos e endereço).
//
// Frente L17: o CPF do titular e o dos dependentes vão para o banco com o
// resumo com segredo (pepper) e uma cópia cifrada, os mesmos da importação do
// Celomar (_shared/person-cpf.ts). Assim a segunda via encontra a família e o
// servidor consegue decifrar o CPF para o Asaas e a LSX. A função SQL
// create_manual_customer_family recusa CPF sem esse resumo.
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { encryptJson, sha256 } from "../_shared/gestor/crypto.ts";
import { errorResponse, jsonResponse, requestId } from "../_shared/gestor/http.ts";
import {
  cpfDigits,
  cpfSecretsFrom,
  protectCpf,
  type CpfSecrets,
} from "../_shared/gestor/person-cpf.ts";

const digits = cpfDigits;
export const validCpf = (value: string) => {
  const cpf = digits(value);
  if (cpf.length !== 11 || /^(.)\1{10}$/.test(cpf)) return false;
  const check = (length: number) => {
    let sum = 0;
    for (let i = 0; i < length; i += 1) sum += Number(cpf[i]) * (length + 1 - i);
    const result = sum % 11 < 2 ? 0 : 11 - (sum % 11);
    return result === Number(cpf[length]);
  };
  return check(9) && check(10);
};

export class InvalidInput extends Error {}

export async function prepareManualCustomerPayload(
  payload: Record<string, unknown>,
  secrets: CpfSecrets,
): Promise<Record<string, unknown>> {
  const titular = payload.titular as Record<string, unknown> | undefined;
  if (!titular || typeof titular.fullName !== "string" || !validCpf(String(titular.cpf ?? ""))) {
    throw new InvalidInput("Nome e CPF do titular são obrigatórios e válidos.");
  }
  const key = secrets.encryptionKey;
  const contacts = Array.isArray(titular.contacts) ? titular.contacts : [];
  const encryptedContacts = await Promise.all(
    contacts.map(async (contact) => {
      const item = contact as Record<string, unknown>;
      const value = String(item.value ?? "").trim();
      if (!value || !["EMAIL", "PHONE", "WHATSAPP"].includes(String(item.kind)))
        throw new InvalidInput("Contato inválido.");
      const normalized = String(item.kind) === "EMAIL" ? value.toLowerCase() : digits(value);
      return {
        kind: String(item.kind),
        valueCiphertext: await encryptJson({ value: normalized }, key),
        valueHash: await sha256(normalized),
        valueMasked: String(item.masked ?? `***${normalized.slice(-4)}`),
        isPrimary: item.isPrimary === true,
      };
    }),
  );
  const cpf = digits(String(titular.cpf));
  const titularCpf = await protectCpf(cpf, secrets);

  const dependents = Array.isArray(payload.dependents) ? payload.dependents : [];
  const preparedDependents = await Promise.all(
    dependents.map(async (dependent) => {
      const item = { ...(dependent as Record<string, unknown>) };
      const dependentCpf = digits(String(item.cpf ?? ""));
      // Campos de CPF vindos do navegador nunca passam: só o servidor calcula.
      delete item.cpfHash;
      delete item.cpfCiphertext;
      delete item.privateDataCiphertext;
      if (!dependentCpf) {
        delete item.cpf;
        return item;
      }
      if (!validCpf(dependentCpf)) throw new InvalidInput("CPF de dependente inválido.");
      const protectedCpf = await protectCpf(dependentCpf, secrets);
      return {
        ...item,
        cpf: dependentCpf,
        cpfHash: protectedCpf.cpfHash,
        cpfCiphertext: protectedCpf.cpfCiphertext,
      };
    }),
  );

  const {
    cpfHash: _ignoredHash,
    cpfCiphertext: _ignoredCiphertext,
    privateDataCiphertext: _ignoredPrivate,
    ...cleanTitular
  } = titular;
  return {
    ...payload,
    titular: {
      ...cleanTitular,
      cpf,
      cpfHash: titularCpf.cpfHash,
      cpfCiphertext: titularCpf.cpfCiphertext,
      contacts: encryptedContacts,
    },
    dependents: preparedDependents,
  };
}

export type ManualCustomerDependencies = {
  env: { get(name: string): string | undefined };
  /** Chama gestor.create_manual_customer_family com o JWT de quem cadastra. */
  createFamily: (
    request: Request,
    payload: Record<string, unknown>,
  ) => Promise<Record<string, unknown>>;
};

export function createManualCustomerHandler(deps: ManualCustomerDependencies) {
  return async (request: Request): Promise<Response> => {
    const id = requestId(request);
    if (request.method === "OPTIONS") return jsonResponse({}, 204);
    if (request.method !== "POST") return jsonResponse({ error: "Method not allowed" }, 405);
    try {
      const payload = (await request.json()) as Record<string, unknown>;
      let rpcPayload: Record<string, unknown>;
      try {
        rpcPayload = await prepareManualCustomerPayload(payload, cpfSecretsFrom(deps.env));
      } catch (error) {
        if (error instanceof InvalidInput) return jsonResponse({ error: error.message }, 422);
        throw error;
      }
      const data = await deps.createFamily(request, rpcPayload);
      return jsonResponse({ ...data, requestId: id }, 201);
    } catch (error) {
      return errorResponse(error, id, 422);
    }
  };
}
