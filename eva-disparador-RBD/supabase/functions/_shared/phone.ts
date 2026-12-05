export function canonicalPhone(raw: string): string {
  let digits = String(raw ?? "")
    .replace(/@.*$/, "")
    .replace(/\D/g, "");
  // Brazilian numbers saved before the mobile ninth digit (55 + DDD + 8 digits)
  // gain the 9 only when the old number is a mobile (starts with 6-9). A
  // landline (starts with 2-5) keeps its 12 digits: adding the 9 would turn it
  // into somebody else's mobile. Kept inline: tests load this function alone.
  if (/^55\d{2}[6-9]\d{7}$/.test(digits)) {
    digits = `${digits.slice(0, 4)}9${digits.slice(4)}`;
  }
  return digits;
}

export function canonicalBrazilianWhatsAppPhone(raw: string): string | null {
  let digits = canonicalPhone(raw);
  if (digits.length === 10 || digits.length === 11) digits = `55${digits}`;
  return digits.length === 13 && digits.startsWith("55") ? digits : null;
}
