/**
 * Máscaras e validação de documento, telefone e CEP do modo vendedor.
 * Regra: validar o dígito verificador ANTES de qualquer consulta externa.
 */

export const onlyDigits = (value: string) => value.replace(/\D/g, "");

/** CNPJ alfanumérico (2026): 12 posições [A-Z0-9] + 2 dígitos verificadores numéricos. */
export const onlyCnpjChars = (value: string) => value.toUpperCase().replace(/[^A-Z0-9]/g, "");

function allSame(value: string) {
  return value.length > 0 && [...value].every((char) => char === value[0]);
}

export function isValidCpf(value: string): boolean {
  const digits = onlyDigits(value);
  if (digits.length !== 11 || allSame(digits)) return false;
  const check = (length: number) => {
    let sum = 0;
    for (let index = 0; index < length; index += 1) {
      sum += Number(digits[index]) * (length + 1 - index);
    }
    const rest = (sum * 10) % 11;
    return rest === 10 ? 0 : rest;
  };
  return check(9) === Number(digits[9]) && check(10) === Number(digits[10]);
}

const CNPJ_WEIGHTS = [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];

/** Dígito verificador do CNPJ (numérico ou alfanumérico): valor do caractere = código ASCII − 48. */
function cnpjCheckDigit(chars: string): number {
  const weights = CNPJ_WEIGHTS.slice(CNPJ_WEIGHTS.length - chars.length);
  let sum = 0;
  for (let index = 0; index < chars.length; index += 1) {
    sum += (chars.charCodeAt(index) - 48) * weights[index];
  }
  const rest = sum % 11;
  return rest < 2 ? 0 : 11 - rest;
}

export function isValidCnpj(value: string): boolean {
  const chars = onlyCnpjChars(value);
  if (!/^[A-Z0-9]{12}\d{2}$/.test(chars) || allSame(chars)) return false;
  const first = cnpjCheckDigit(chars.slice(0, 12));
  const second = cnpjCheckDigit(chars.slice(0, 12) + String(first));
  return chars.endsWith(`${first}${second}`);
}

/** CNPJ só com números: é o único que as bases públicas consultam hoje. */
export const isNumericCnpj = (value: string) => /^\d{14}$/.test(onlyCnpjChars(value));

export function formatCpf(value: string): string {
  const d = onlyDigits(value).slice(0, 11);
  return d
    .replace(/^(\d{3})(\d)/, "$1.$2")
    .replace(/^(\d{3})\.(\d{3})(\d)/, "$1.$2.$3")
    .replace(/\.(\d{3})(\d)/, ".$1-$2");
}

export function formatCnpj(value: string): string {
  const c = onlyCnpjChars(value).slice(0, 14);
  return c
    .replace(/^([A-Z0-9]{2})([A-Z0-9])/, "$1.$2")
    .replace(/^([A-Z0-9]{2})\.([A-Z0-9]{3})([A-Z0-9])/, "$1.$2.$3")
    .replace(/\.([A-Z0-9]{3})([A-Z0-9])/, ".$1/$2")
    .replace(/([A-Z0-9]{4})([A-Z0-9])/, "$1-$2");
}

/** Telefone brasileiro: DDD + 8 ou 9 dígitos; o 55 na frente é aceito e removido na máscara. */
export function formatPhoneBr(value: string): string {
  let d = onlyDigits(value);
  if (d.length > 11 && d.startsWith("55")) d = d.slice(2);
  d = d.slice(0, 11);
  if (d.length <= 2) return d;
  const ddd = d.slice(0, 2);
  const rest = d.slice(2);
  if (rest.length <= 4) return `(${ddd}) ${rest}`;
  if (d.length <= 10) return `(${ddd}) ${rest.slice(0, 4)}-${rest.slice(4)}`;
  return `(${ddd}) ${rest.slice(0, 5)}-${rest.slice(5)}`;
}

export function isValidPhoneBr(value: string): boolean {
  let d = onlyDigits(value);
  if (d.length > 11 && d.startsWith("55")) d = d.slice(2);
  if (d.length !== 10 && d.length !== 11) return false;
  if (Number(d.slice(0, 2)) < 11) return false;
  return d.length === 10 || d[2] === "9";
}

export function formatCep(value: string): string {
  const d = onlyDigits(value).slice(0, 8);
  return d.length > 5 ? `${d.slice(0, 5)}-${d.slice(5)}` : d;
}

export const isValidCep = (value: string) =>
  /^\d{8}$/.test(onlyDigits(value)) && !allSame(onlyDigits(value));

/** Documento do cliente na máscara certa para o tipo (pessoa = CPF, empresa = CNPJ). */
export function formatDocument(value: string, kind: "PERSON" | "COMPANY"): string {
  return kind === "COMPANY" ? formatCnpj(value) : formatCpf(value);
}

/** Guarda sem máscara (contrato: `CustomerDraft.document`). */
export function normalizeDocument(value: string, kind: "PERSON" | "COMPANY"): string {
  return kind === "COMPANY" ? onlyCnpjChars(value).slice(0, 14) : onlyDigits(value).slice(0, 11);
}

export function isValidDocument(value: string, kind: "PERSON" | "COMPANY"): boolean {
  return kind === "COMPANY" ? isValidCnpj(value) : isValidCpf(value);
}
