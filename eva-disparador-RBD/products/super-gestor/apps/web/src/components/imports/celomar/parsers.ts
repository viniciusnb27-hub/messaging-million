/**
 * Conversões de campos de planilha brasileira. Cada função devolve
 * `{ ok: true, value }` ou `{ ok: false, message }` em português, para o
 * relatório de erros por linha.
 */

export type FieldResult<T> = { ok: true; value: T } | { ok: false; message: string };

const ok = <T>(value: T): FieldResult<T> => ({ ok: true, value });
const fail = <T>(message: string): FieldResult<T> => ({ ok: false, message });

/** Valor em reais (`1.234,56`, `1234,56`, `R$ 1.234,56`) para centavos. */
export function parseMoneyCents(raw: string): FieldResult<number> {
  let text = raw.replace(/\s/g, "").replace(/^R\$/i, "");
  if (!text) return fail("Valor vazio.");
  let negative = false;
  if (text.startsWith("-")) {
    negative = true;
    text = text.slice(1);
  }

  let integerPart: string;
  let decimalPart = "";
  if (text.includes(",")) {
    const [left = "", right = "", ...rest] = text.split(",");
    if (rest.length > 0) return fail(`Valor inválido: "${raw}". Use vírgula só para centavos.`);
    if (left.includes(".") && !/^\d{1,3}(\.\d{3})+$/.test(left)) {
      return fail(`Valor inválido: "${raw}". Separe milhares com ponto: 1.234,56.`);
    }
    integerPart = left.replace(/\./g, "");
    decimalPart = right;
  } else if (/^\d{1,3}(\.\d{3})+$/.test(text)) {
    integerPart = text.replace(/\./g, "");
  } else if (/^\d+\.\d{1,2}$/.test(text)) {
    [integerPart = "", decimalPart = ""] = text.split(".");
  } else {
    integerPart = text;
  }

  if (!/^\d+$/.test(integerPart || "0") || !/^\d{0,2}$/.test(decimalPart)) {
    return fail(`Valor inválido: "${raw}". Use o formato 1.234,56.`);
  }
  const cents = Number(integerPart || "0") * 100 + Number(decimalPart.padEnd(2, "0"));
  if (!Number.isSafeInteger(cents)) return fail(`Valor fora do limite: "${raw}".`);
  return ok(negative ? -cents : cents);
}

/** Percentual com vírgula (`1,99`, `2%`) para pontos-base (199, 200). */
export function parsePercentBasisPoints(raw: string): FieldResult<number> {
  const text = raw.replace(/\s/g, "").replace(/%$/, "").replace(",", ".");
  if (!text) return ok(0);
  if (!/^\d+(\.\d{1,2})?$/.test(text)) {
    return fail(`Percentual inválido: "${raw}". Use até duas casas decimais, por exemplo 1,99.`);
  }
  const [integerPart = "0", decimalPart = ""] = text.split(".");
  return ok(Number(integerPart) * 100 + Number(decimalPart.padEnd(2, "0")));
}

export function parseInteger(raw: string, label: string): FieldResult<number> {
  const text = raw.replace(/\s/g, "").replace(/\.(?=\d{3}(\D|$))/g, "");
  if (!/^\d+$/.test(text)) return fail(`${label} inválido: "${raw}". Use um número inteiro.`);
  const value = Number(text);
  if (!Number.isSafeInteger(value)) return fail(`${label} fora do limite: "${raw}".`);
  return ok(value);
}

function isoFromParts(year: number, month: number, day: number): string | null {
  const date = new Date(Date.UTC(year, month - 1, day));
  if (
    date.getUTCFullYear() !== year ||
    date.getUTCMonth() !== month - 1 ||
    date.getUTCDate() !== day
  ) {
    return null;
  }
  return date.toISOString().slice(0, 10);
}

/** Data `dd/mm/aaaa` (ou `aaaa-mm-dd`) para ISO `aaaa-mm-dd`. */
export function parseDate(raw: string): FieldResult<string> {
  const text = raw.trim();
  let iso: string | null = null;
  const br = /^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$/.exec(text);
  const isoMatch = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  if (br) iso = isoFromParts(Number(br[3]), Number(br[2]), Number(br[1]));
  else if (isoMatch)
    iso = isoFromParts(Number(isoMatch[1]), Number(isoMatch[2]), Number(isoMatch[3]));
  else return fail(`Data inválida: "${raw}". Use dd/mm/aaaa.`);
  if (!iso) return fail(`Data inexistente: "${raw}".`);
  if (iso < "1950-01-01" || iso > "2100-12-31")
    return fail(`Data fora do intervalo aceito: "${raw}".`);
  return ok(iso);
}

export function formatDateBr(iso: string): string {
  const [year, month, day] = iso.split("-");
  return `${day}/${month}/${year}`;
}

export function formatCents(cents: number): string {
  const negative = cents < 0;
  const absolute = Math.abs(cents);
  const reais = Math.floor(absolute / 100)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  const centavos = String(absolute % 100).padStart(2, "0");
  return `${negative ? "-" : ""}R$ ${reais},${centavos}`;
}

export function addDaysIso(iso: string, days: number): string {
  const date = new Date(`${iso}T12:00:00Z`);
  date.setUTCDate(date.getUTCDate() + days);
  return date.toISOString().slice(0, 10);
}

export function validCpf(value: string): boolean {
  if (!/^\d{11}$/.test(value) || /^(\d)\1{10}$/.test(value)) return false;
  const digit = (length: number) => {
    let sum = 0;
    for (let index = 0; index < length; index += 1) {
      sum += Number(value[index]) * (length + 1 - index);
    }
    const remainder = (sum * 10) % 11;
    return remainder === 10 ? 0 : remainder;
  };
  return value[9] === String(digit(9)) && value[10] === String(digit(10));
}

/** CNPJ numérico ou alfanumérico (mesma regra de supabase/functions/_shared/cnpj.ts). */
export function validCnpj(value: string): boolean {
  if (!/^[A-Z0-9]{12}\d{2}$/.test(value)) return false;
  if (/^([A-Z0-9])\1{11}\d{2}$/.test(value)) return false;
  const calculateDigit = (base: string, weights: number[]) => {
    const sum = [...base].reduce(
      (total, char, index) => total + (char.charCodeAt(0) - 48) * (weights[index] ?? 0),
      0,
    );
    const remainder = sum % 11;
    return remainder < 2 ? 0 : 11 - remainder;
  };
  const first = calculateDigit(value.slice(0, 12), [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]);
  const second = calculateDigit(
    value.slice(0, 12) + String(first),
    [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2],
  );
  return value.endsWith(`${first}${second}`);
}

export type DocumentType = "CPF" | "CNPJ";

export function parseDocument(raw: string): FieldResult<{ type: DocumentType; value: string }> {
  const compact = raw
    .trim()
    .toUpperCase()
    .replace(/[.\-/\s]/g, "");
  if (!compact) return fail("CPF/CNPJ vazio.");
  if (/^\d{11}$/.test(compact)) {
    return validCpf(compact)
      ? ok({ type: "CPF", value: compact })
      : fail(`CPF inválido: "${raw}". Confira os dígitos verificadores.`);
  }
  if (/^[A-Z0-9]{14}$/.test(compact)) {
    return validCnpj(compact)
      ? ok({ type: "CNPJ", value: compact })
      : fail(`CNPJ inválido: "${raw}". Confira os dígitos verificadores.`);
  }
  return fail(`CPF/CNPJ inválido: "${raw}". CPF tem 11 dígitos e CNPJ tem 14.`);
}

/** Placa antiga (ABC1234) ou Mercosul (ABC1D23). */
export function parsePlate(raw: string): FieldResult<string> {
  const plate = raw.toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (!/^[A-Z]{3}\d[A-Z0-9]\d{2}$/.test(plate)) {
    return fail(`Placa inválida: "${raw}". Use ABC1234 ou ABC1D23.`);
  }
  return ok(plate);
}

export function parseRenavam(raw: string): FieldResult<string> {
  const digits = raw.replace(/\D/g, "");
  if (!/^\d{9,11}$/.test(digits) || /^0+$/.test(digits)) {
    return fail(`RENAVAM inválido: "${raw}". Use de 9 a 11 dígitos.`);
  }
  return ok(digits.padStart(11, "0"));
}

export function parseChassis(raw: string): FieldResult<string> {
  const chassis = raw.toUpperCase().replace(/[^A-Z0-9]/g, "");
  if (!/^[A-HJ-NPR-Z0-9]{17}$/.test(chassis)) {
    return fail(`Chassi inválido: "${raw}". Use 17 caracteres, sem I, O ou Q.`);
  }
  return ok(chassis);
}

export function parsePhone(raw: string): FieldResult<string> {
  let digits = raw.replace(/\D/g, "");
  if (digits.length === 13 && digits.startsWith("55")) digits = digits.slice(2);
  if (!/^\d{10,11}$/.test(digits)) {
    return fail(`Telefone inválido: "${raw}". Use DDD + número, por exemplo (41) 99999-0000.`);
  }
  return ok(digits);
}

export function parseEmail(raw: string): FieldResult<string> {
  const email = raw.trim().toLowerCase();
  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) return fail(`E-mail inválido: "${raw}".`);
  return ok(email);
}

/** Data de hoje em America/Sao_Paulo, em ISO. */
export function todayInSaoPaulo(now = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).format(now);
  return parts;
}
