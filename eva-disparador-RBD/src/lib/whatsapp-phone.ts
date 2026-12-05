export type CanonicalWhatsAppPhone = { ok: true; canonical: string } | { ok: false; error: string };

/**
 * Normalizes a Brazilian mobile WhatsApp number to 13 E.164 digits.
 *
 * This deliberately does not guess digit substitutions. A number missing the
 * mobile ninth digit after an explicit +55 is ambiguous and must be corrected
 * by the operator before it can enter a controlled campaign.
 */
export function normalizeBrazilianWhatsAppPhone(raw: string): CanonicalWhatsAppPhone {
  let digits = String(raw ?? "")
    .replace(/@.*$/, "")
    .replace(/\D/g, "");

  if (digits.startsWith("0")) digits = digits.slice(1);

  if (digits.length === 10) {
    // Only an old mobile (6-9) gains the 9; a landline (2-5) is rejected
    // instead of becoming somebody else's mobile (CRM-03).
    if (!/^\d{2}[6-9]/.test(digits)) {
      return {
        ok: false,
        error: "Número fixo não recebe WhatsApp de campanha; informe um celular.",
      };
    }
    digits = `55${digits.slice(0, 2)}9${digits.slice(2)}`;
  } else if (digits.length === 11) {
    digits = `55${digits}`;
  } else if (digits.length === 12 && digits.startsWith("55")) {
    return {
      ok: false,
      error: "Número com +55 sem o nono dígito; revise antes de importar.",
    };
  }

  if (!/^55[1-9]\d9\d{8}$/.test(digits)) {
    return { ok: false, error: "Informe um celular brasileiro válido com DDD." };
  }

  return { ok: true, canonical: digits };
}
