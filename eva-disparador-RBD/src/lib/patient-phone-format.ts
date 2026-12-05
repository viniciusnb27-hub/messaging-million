/** Keeps Brazilian DDD + phone digits in national form for API/storage. */
export function patientPhoneDigits(value: string): string {
  // "0 41 99234-5678": the national trunk 0 is not part of the DDD; kept, it
  // pushed the last digit out and the code went to a number that cannot exist.
  const digits = value.replace(/\D/g, "").replace(/^0+/, "");
  const explicitlyInternational = /^\s*\+\s*55/.test(value);
  // "5541992345678" typed without "+": more than 11 digits starting with the
  // country code is the international form, never DDD 55 plus extra digits.
  const local =
    digits.startsWith("55") && (explicitlyInternational || digits.length > 11)
      ? digits.slice(2)
      : digits;
  return local.slice(0, 11);
}

export type PatientWhatsAppPhone =
  | { ok: true; national: string; international: string }
  | { ok: false; reason: "landline" | "invalid" };

/**
 * The one rule for the patient's WhatsApp number, shared by the sign-up form
 * and the patient BFF. Accepts it with or without +55 and with or without the
 * mobile 9: "(41) 9234-5678" is the same mobile as "(41) 99234-5678". The 9
 * is added only to an 8-digit number in the mobile range (6-9); a landline
 * (2-5) never gets it, because the result would be somebody else's mobile
 * (same rule as canonicalPhone in the Edges and private.eva_br_mobile_ninth_digit).
 * `international` (55 + DDD + 9 digits) is the form the Edge and the database store.
 */
export function patientWhatsAppPhone(value: string): PatientWhatsAppPhone {
  let national = patientPhoneDigits(value);
  if (/^[1-9]{2}[6-9]\d{7}$/.test(national))
    national = `${national.slice(0, 2)}9${national.slice(2)}`;
  if (/^[1-9]{2}9\d{8}$/.test(national))
    return { ok: true, national, international: `55${national}` };
  return { ok: false, reason: /^[1-9]{2}[2-5]\d{7}$/.test(national) ? "landline" : "invalid" };
}

/** Formats the patient's national phone for display without changing its value. */
export function formatPatientPhone(value: string): string {
  const digits = patientPhoneDigits(value);
  if (digits.length <= 2) return digits;
  const ddd = digits.slice(0, 2);
  const number = digits.slice(2);
  if (number.length <= 4) return `(${ddd}) ${number}`;
  if (digits.length === 11) return `(${ddd}) ${number.slice(0, 5)}-${number.slice(5)}`;
  return `(${ddd}) ${number.slice(0, 4)}-${number.slice(4)}`;
}

/** Returns the caret after the requested digit ordinal, skipping mask separators. */
export function patientPhoneCaretPosition(formatted: string, digitOrdinal: number): number {
  if (digitOrdinal <= 0) return 0;
  let seen = 0;
  let index = 0;
  for (; index < formatted.length; index += 1) {
    if (/\d/.test(formatted[index])) seen += 1;
    if (seen >= digitOrdinal) {
      index += 1;
      while (index < formatted.length && !/\d/.test(formatted[index])) index += 1;
      return index;
    }
  }
  return formatted.length;
}
