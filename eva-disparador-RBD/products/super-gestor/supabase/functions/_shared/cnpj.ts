export function normalizeCnpj(value: unknown): string {
  return String(value ?? "")
    .trim()
    .toUpperCase()
    .replace(/[.\-/\s]/g, "");
}

export function hasOnlyCnpjFormatting(value: unknown): boolean {
  return /^[A-Z0-9.\-/\s]+$/i.test(String(value ?? "").trim());
}

export function validCnpj(value: string): boolean {
  if (!/^[A-Z0-9]{12}\d{2}$/.test(value)) return false;
  if (/^([A-Z0-9])\1{11}\d{2}$/.test(value)) return false;

  const calculateDigit = (base: string, weights: number[]) => {
    const sum = [...base].reduce(
      (total, char, index) => total + (char.charCodeAt(0) - 48) * weights[index],
      0,
    );
    const remainder = sum % 11;
    return remainder < 2 ? 0 : 11 - remainder;
  };

  const first = calculateDigit(value.slice(0, 12), [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]);
  const second = calculateDigit(
    value.slice(0, 12) + first,
    [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2],
  );
  return value.endsWith(`${first}${second}`);
}
