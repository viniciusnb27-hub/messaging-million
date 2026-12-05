// MobiMedical pelo WhatsApp (flag eva.whatsapp_cadastro_chat): CPF, PIN, código e data de
// nascimento digitados no chat saem da mensagem ANTES de ela ser gravada e antes de qualquer
// IA. A mensagem fica com um marcador ("[CPF recebido]") e o valor segue lacrado para a
// máquina de estados do cadastro (eva_whatsapp_chat_seal). Lógica pura, sem banco.

export type SensitiveKind = "CPF" | "PIN" | "BIRTH_DATE" | "OTP";

export type SealedInput = { kind: SensitiveKind; value: string };

export type SensitiveClassification = {
  content: string;
  sealed: SealedInput | null;
  redacted: boolean;
};

export const SENSITIVE_PLACEHOLDERS: Record<SensitiveKind, string> = {
  CPF: "[CPF recebido]",
  PIN: "[PIN recebido]",
  BIRTH_DATE: "[data de nascimento recebida]",
  OTP: "[código recebido]",
};

// 11 dígitos com pontos, traços ou espaços entre eles (mesmo formato do pronto atendimento).
const CPF_SHAPED = /(?<!\d)(?:\d[\s.-]?){10}\d(?!\d)/g;
const DATE_SHAPED = /(?<!\d)(\d{1,2})\s*[/.\-\s]\s*(\d{1,2})\s*[/.\-\s]\s*(\d{4}|\d{2})(?!\d)/g;
// "02 de agosto de 1999", "2 agosto 99": mês por extenso em pt-BR (com ou sem acento).
const MONTHS: Record<string, string> = {
  janeiro: "01",
  fevereiro: "02",
  marco: "03",
  abril: "04",
  maio: "05",
  junho: "06",
  julho: "07",
  agosto: "08",
  setembro: "09",
  outubro: "10",
  novembro: "11",
  dezembro: "12",
};
const DATE_WORDS =
  /(?<!\d)(\d{1,2})\s*(?:de\s+)?(janeiro|fevereiro|mar[cç]o|abril|maio|junho|julho|agosto|setembro|outubro|novembro|dezembro)\s*(?:de\s+)?(\d{4}|\d{2})(?!\d)/giu;
const DIGIT_RUN = /(?<!\d)\d(?:[\s.-]?\d){2,}(?!\d)/g;

/** Ano de 2 dígitos vira 4 (mesma regra do parseBirthDate): acima do ano atual é 19xx. */
export function expandBirthYear(year: string, now = new Date()): string {
  if (year.length === 4) return year;
  const current = Number(
    new Intl.DateTimeFormat("en-US", { timeZone: "America/Sao_Paulo", year: "numeric" }).format(
      now,
    ),
  );
  return String(Number(year) + (Number(year) > current % 100 ? 1900 : 2000));
}

export function onlyDigits(value: string): string {
  return value.replace(/\D/g, "");
}

/** CPF check digits (same rule as private.eva_clinic_valid_cpf). */
export function isValidCpf(value: string): boolean {
  const cpf = onlyDigits(value);
  if (!/^\d{11}$/.test(cpf) || /^(\d)\1{10}$/.test(cpf)) return false;
  const digits = [...cpf].map(Number);
  const check = (length: number) => {
    const sum = digits
      .slice(0, length)
      .reduce((acc, digit, index) => acc + digit * (length + 1 - index), 0);
    const rest = (sum * 10) % 11;
    return rest === 10 ? 0 : rest;
  };
  return check(9) === digits[9] && check(10) === digits[10];
}

/**
 * Replaces sensitive values in an inbound message. CPF-shaped values that pass the check
 * digits are always replaced while the chat registration is on; anything else only when the
 * current step expects it (a 4-digit run is a PIN only on a PIN step).
 */
export function classifySensitiveInbound(
  content: string,
  expected: SensitiveKind | null,
): SensitiveClassification {
  let sealed: SealedInput | null = null;
  let output = content;
  const seal = (kind: SensitiveKind, value: string) => {
    if (!sealed && value.length >= 4 && value.length <= 20) sealed = { kind, value };
  };

  if (expected === "BIRTH_DATE") {
    output = output.replace(DATE_WORDS, (_match, day: string, month: string, year: string) => {
      const key = month.toLowerCase().replace("ç", "c");
      seal("BIRTH_DATE", `${day.padStart(2, "0")}/${MONTHS[key]}/${expandBirthYear(year)}`);
      return SENSITIVE_PLACEHOLDERS.BIRTH_DATE;
    });
    output = output.replace(DATE_SHAPED, (_match, day: string, month: string, year: string) => {
      seal(
        "BIRTH_DATE",
        `${day.padStart(2, "0")}/${month.padStart(2, "0")}/${expandBirthYear(year)}`,
      );
      return SENSITIVE_PLACEHOLDERS.BIRTH_DATE;
    });
    output = output.replace(/(?<!\d)\d{8}(?!\d)/g, (match) => {
      seal("BIRTH_DATE", `${match.slice(0, 2)}/${match.slice(2, 4)}/${match.slice(4)}`);
      return SENSITIVE_PLACEHOLDERS.BIRTH_DATE;
    });
  }

  output = output.replace(CPF_SHAPED, (match) => {
    const digits = onlyDigits(match);
    if (expected !== "CPF" && !isValidCpf(digits)) return match;
    seal("CPF", digits);
    return SENSITIVE_PLACEHOLDERS.CPF;
  });

  if (expected === "PIN" || expected === "OTP" || expected === "CPF") {
    // Any other short run of digits on these steps is a mistyped secret: never stored.
    output = output.replace(DIGIT_RUN, (match) => {
      const digits = onlyDigits(match);
      const kind: SensitiveKind = expected;
      if (expected === "PIN" && digits.length === 4) seal("PIN", digits);
      else if (expected === "OTP" && digits.length === 6) seal("OTP", digits);
      else if (expected === "CPF" && digits.length >= 4) seal("CPF", digits);
      else if (digits.length >= 4) seal(kind, digits);
      return SENSITIVE_PLACEHOLDERS[kind];
    });
  }

  return { content: output, sealed, redacted: output !== content };
}
