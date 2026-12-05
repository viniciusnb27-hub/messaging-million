/**
 * Máscara e validação de CPF e CNPJ para a segunda via pública.
 * Funções puras: sem React, sem rede.
 */

export type DocumentKind = "CPF" | "CNPJ";

export function onlyDigits(value: string): string {
  return value.replace(/\D/g, "");
}

/**
 * Aplica a máscara enquanto a pessoa digita. Até 11 dígitos usa o formato de
 * CPF (000.000.000-00); do 12º em diante passa para CNPJ (00.000.000/0000-00).
 * Dígitos além de 14 são descartados.
 */
export function formatCpfCnpj(value: string): string {
  const digits = onlyDigits(value).slice(0, 14);
  if (digits.length <= 11) {
    return digits
      .replace(/^(\d{3})(\d)/, "$1.$2")
      .replace(/^(\d{3})\.(\d{3})(\d)/, "$1.$2.$3")
      .replace(/^(\d{3})\.(\d{3})\.(\d{3})(\d)/, "$1.$2.$3-$4");
  }
  return digits
    .replace(/^(\d{2})(\d)/, "$1.$2")
    .replace(/^(\d{2})\.(\d{3})(\d)/, "$1.$2.$3")
    .replace(/^(\d{2})\.(\d{3})\.(\d{3})(\d)/, "$1.$2.$3/$4")
    .replace(/^(\d{2})\.(\d{3})\.(\d{3})\/(\d{4})(\d)/, "$1.$2.$3/$4-$5");
}

function allSameDigit(digits: string): boolean {
  return /^(\d)\1*$/.test(digits);
}

export function isValidCpf(value: string): boolean {
  const digits = onlyDigits(value);
  if (digits.length !== 11 || allSameDigit(digits)) return false;
  const numbers = digits.split("").map(Number);
  for (const position of [9, 10]) {
    let sum = 0;
    for (let index = 0; index < position; index += 1) {
      sum += (numbers[index] ?? 0) * (position + 1 - index);
    }
    const check = ((sum * 10) % 11) % 10;
    if (check !== numbers[position]) return false;
  }
  return true;
}

export function isValidCnpj(value: string): boolean {
  const digits = onlyDigits(value);
  if (digits.length !== 14 || allSameDigit(digits)) return false;
  const numbers = digits.split("").map(Number);
  const weights = [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];
  for (const position of [12, 13]) {
    const slice = weights.slice(weights.length - position);
    let sum = 0;
    for (let index = 0; index < position; index += 1) {
      sum += (numbers[index] ?? 0) * (slice[index] ?? 0);
    }
    const rest = sum % 11;
    const check = rest < 2 ? 0 : 11 - rest;
    if (check !== numbers[position]) return false;
  }
  return true;
}

export type IdentifierValidation =
  | { valid: true; kind: DocumentKind; digits: string }
  | { valid: false; kind?: DocumentKind; digits: string; message: string };

/** Valida o CPF ou CNPJ e devolve uma mensagem em português simples. */
export function validateIdentifier(value: string): IdentifierValidation {
  const digits = onlyDigits(value);
  if (digits.length === 0) {
    return { valid: false, digits, message: "Digite o seu CPF ou CNPJ." };
  }
  if (digits.length === 11) {
    return isValidCpf(digits)
      ? { valid: true, kind: "CPF", digits }
      : {
          valid: false,
          kind: "CPF",
          digits,
          message: "Este CPF não é válido. Confira os números.",
        };
  }
  if (digits.length === 14) {
    return isValidCnpj(digits)
      ? { valid: true, kind: "CNPJ", digits }
      : {
          valid: false,
          kind: "CNPJ",
          digits,
          message: "Este CNPJ não é válido. Confira os números.",
        };
  }
  return {
    valid: false,
    digits,
    message:
      digits.length < 11
        ? "Faltam números. O CPF tem 11 dígitos."
        : "Faltam números. O CNPJ tem 14 dígitos.",
  };
}
