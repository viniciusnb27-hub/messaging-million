/**
 * Accepts the Brazilian formats that spreadsheets usually export, without changing
 * the canonical ones the templates already use:
 * - dates: "31/12/2026" or "1/2/2026" become "2026-12-31" / "2026-02-01"; ISO stays ISO;
 * - money in *_cents columns: a value WITH comma is read as reais ("R$ 1.234,56" -> "123456");
 *   digits only keep meaning cents ("123456"). Anything else is left untouched so the
 *   schema rejects it (e.g. "1.234" is ambiguous and is not guessed).
 */

const BR_DATE = /^(\d{1,2})\/(\d{1,2})\/(\d{4})$/;
const BR_MONEY = /^(-)?(?:R\$)?\s*(-)?(\d{1,3}(?:\.\d{3})+|\d+),(\d{1,2})$/;

export function brDateToIso(value: unknown): unknown {
  if (typeof value !== "string") return value;
  const match = BR_DATE.exec(value.trim());
  if (!match) return value;
  const [, day = "", month = "", year = ""] = match;
  return `${year}-${month.padStart(2, "0")}-${day.padStart(2, "0")}`;
}

export function brMoneyToCents(value: unknown): unknown {
  if (typeof value !== "string") return value;
  const compact = value.trim().replace(/\s+/g, " ");
  if (!compact.includes(",")) return value;
  const match = BR_MONEY.exec(compact);
  if (!match) return value;
  const [, signBefore, signAfter, integerPart = "", decimals = ""] = match;
  const negative = Boolean(signBefore ?? signAfter);
  const cents = BigInt(integerPart.replaceAll(".", "")) * 100n + BigInt(decimals.padEnd(2, "0"));
  if (cents === 0n) return "0";
  return `${negative ? "-" : ""}${cents.toString()}`;
}
