import { hasOnlyCnpjFormatting, normalizeCnpj, validCnpj } from "./cnpj.ts";

function assertEquals(actual: unknown, expected: unknown) {
  if (actual !== expected) {
    throw new Error(`Expected ${String(expected)}, received ${String(actual)}.`);
  }
}

Deno.test("normalizes and validates Receita's alphanumeric CNPJ example", () => {
  const cnpj = normalizeCnpj("12.ABC.345/01DE-35");
  assertEquals(cnpj, "12ABC34501DE35");
  assertEquals(hasOnlyCnpjFormatting("12.ABC.345/01DE-35"), true);
  assertEquals(validCnpj(cnpj), true);
  assertEquals(validCnpj("12ABC34501DE36"), false);
});

Deno.test("keeps numeric CNPJ validation backward compatible", () => {
  assertEquals(validCnpj("11222333000181"), true);
  assertEquals(validCnpj("11222333000180"), false);
  assertEquals(validCnpj("00000000000000"), false);
});
