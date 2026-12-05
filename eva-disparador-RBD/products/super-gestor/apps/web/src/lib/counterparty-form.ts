import { digitsOnly, normalizeIdentifier } from "./portfolio-profile";

/**
 * Cadastro de cliente (contraparte PF ou PJ) da carteira de veículos.
 * O payload segue a ação `upsert-counterparty` da Edge Function
 * `asset-operations`, com endereço e CNH (nomes combinados com a Frente 26).
 */

export type CounterpartyPersonType = "PERSON" | "LEGAL_ENTITY";

export interface CounterpartyDraft {
  personType: CounterpartyPersonType;
  displayName: string;
  identifier: string;
  tradeName: string;
  billingPhone: string;
  billingEmail: string;
  externalReference: string;
  postalCode: string;
  street: string;
  number: string;
  complement: string;
  district: string;
  city: string;
  state: string;
  driverLicenseNumber: string;
}

export type CounterpartyErrors = Partial<Record<keyof CounterpartyDraft, string>>;

export const emptyCounterpartyDraft: CounterpartyDraft = {
  personType: "PERSON",
  displayName: "",
  identifier: "",
  tradeName: "",
  billingPhone: "",
  billingEmail: "",
  externalReference: "",
  postalCode: "",
  street: "",
  number: "",
  complement: "",
  district: "",
  city: "",
  state: "",
  driverLicenseNumber: "",
};

export const BRAZILIAN_STATES = [
  "AC",
  "AL",
  "AP",
  "AM",
  "BA",
  "CE",
  "DF",
  "ES",
  "GO",
  "MA",
  "MT",
  "MS",
  "MG",
  "PA",
  "PB",
  "PR",
  "PE",
  "PI",
  "RJ",
  "RN",
  "RS",
  "RO",
  "RR",
  "SC",
  "SP",
  "SE",
  "TO",
] as const;

export function isValidCpf(value: string): boolean {
  const digits = digitsOnly(value);
  if (digits.length !== 11 || /^(\d)\1+$/.test(digits)) return false;
  const check = (length: number) => {
    let sum = 0;
    for (let index = 0; index < length; index += 1)
      sum += Number(digits[index]) * (length + 1 - index);
    return ((sum * 10) % 11) % 10;
  };
  return check(9) === Number(digits[9]) && check(10) === Number(digits[10]);
}

/** CNPJ numérico ou alfanumérico (12 caracteres + 2 dígitos verificadores). */
export function isValidCnpj(value: string): boolean {
  const normalized = normalizeIdentifier(value);
  if (!/^[A-Z0-9]{12}\d{2}$/.test(normalized)) return false;
  if (/^([A-Z0-9])\1{11}\d{2}$/.test(normalized)) return false;
  const digit = (base: string, weights: readonly number[]) => {
    const sum = [...base].reduce(
      (total, char, index) => total + (char.charCodeAt(0) - 48) * (weights[index] ?? 0),
      0,
    );
    const remainder = sum % 11;
    return remainder < 2 ? 0 : 11 - remainder;
  };
  const base = normalized.slice(0, 12);
  const first = digit(base, [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]);
  const second = digit(`${base}${first}`, [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]);
  return normalized.endsWith(`${first}${second}`);
}

export function validateCounterpartyDraft(draft: CounterpartyDraft): CounterpartyErrors {
  const errors: CounterpartyErrors = {};
  const person = draft.personType === "PERSON";
  if (draft.displayName.trim().length < 3) {
    errors.displayName = person ? "Informe o nome completo." : "Informe a razão social.";
  }
  if (person ? !isValidCpf(draft.identifier) : !isValidCnpj(draft.identifier)) {
    errors.identifier = person ? "Informe um CPF válido." : "Informe um CNPJ válido.";
  }
  const phone = digitsOnly(draft.billingPhone);
  const email = draft.billingEmail.trim();
  if (!phone && !email) {
    errors.billingPhone = "Informe o WhatsApp ou o e-mail de cobrança.";
  } else if (phone && (phone.length < 10 || phone.length > 11)) {
    errors.billingPhone = "Informe o telefone com DDD.";
  }
  if (email && !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    errors.billingEmail = "Informe um e-mail válido.";
  }
  const postalCode = digitsOnly(draft.postalCode);
  if (postalCode && postalCode.length !== 8) errors.postalCode = "O CEP tem 8 dígitos.";
  const state = draft.state.trim().toUpperCase();
  if (state && !(BRAZILIAN_STATES as readonly string[]).includes(state)) {
    errors.state = "Escolha a UF.";
  }
  const hasAddress = [draft.postalCode, draft.street, draft.number, draft.district, draft.city]
    .map((value) => value.trim())
    .some(Boolean);
  if (hasAddress) {
    if (!draft.street.trim()) errors.street = "Informe o logradouro.";
    if (!draft.city.trim()) errors.city = "Informe a cidade.";
    if (!state) errors.state = "Escolha a UF.";
  }
  const license = digitsOnly(draft.driverLicenseNumber);
  if (person && license && license.length !== 11) {
    errors.driverLicenseNumber = "A CNH tem 11 dígitos.";
  }
  return errors;
}

/** Payload de `upsert-counterparty`. Campos vazios vão como texto vazio. */
export function buildCounterpartyPayload(draft: CounterpartyDraft): Record<string, string> {
  const person = draft.personType === "PERSON";
  const displayName = draft.displayName.trim();
  return {
    externalReference: draft.externalReference.trim(),
    displayName,
    legalName: person ? "" : displayName,
    tradeName: person ? "" : draft.tradeName.trim(),
    identifier: normalizeIdentifier(draft.identifier),
    billingPhone: digitsOnly(draft.billingPhone),
    billingEmail: draft.billingEmail.trim().toLowerCase(),
    status: "ACTIVE",
    postalCode: digitsOnly(draft.postalCode),
    street: draft.street.trim(),
    number: draft.number.trim(),
    complement: draft.complement.trim(),
    district: draft.district.trim(),
    city: draft.city.trim(),
    state: draft.state.trim().toUpperCase(),
    driverLicenseNumber: person ? digitsOnly(draft.driverLicenseNumber) : "",
  };
}
