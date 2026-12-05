// Shared by the login screen (early feedback) and the patient BFF (enforced).
// A 4-digit PIN has 10,000 values; these are the ones people pick first.
const COMMON_PINS = new Set([
  "0852",
  "1004",
  "1010",
  "1230",
  "1357",
  "1470",
  "2468",
  "2580",
  "3690",
  "6969",
  "7410",
  "9630",
]);

/** True for repeated, sequential, paired, keypad-pattern, year-like and other easily guessed PINs. */
export function isTrivialPatientPin(pin: string): boolean {
  if (!/^\d{4}$/.test(pin)) return true;
  const digits = [...pin].map(Number);
  if (digits.every((digit) => digit === digits[0])) return true; // 1111
  const step = digits[1] - digits[0];
  if (
    Math.abs(step) === 1 &&
    digits.every((digit, index) => index === 0 || digit - digits[index - 1] === step)
  )
    return true; // 1234, 4321
  if (pin[0] === pin[2] && pin[1] === pin[3]) return true; // 1212
  if (pin[0] === pin[1] && pin[2] === pin[3]) return true; // 1122
  if (pin[0] === pin[3] && pin[1] === pin[2]) return true; // 1221
  const year = Number(pin);
  if (year >= 1950 && year <= 2039) return true; // birth or current years
  return COMMON_PINS.has(pin);
}

export const PATIENT_PIN_RULE_TEXT =
  "Evite números repetidos (1111), sequências (1234), pares (1212 ou 1122), anos (1990) e PINs muito comuns, como 2580 ou 1357.";
