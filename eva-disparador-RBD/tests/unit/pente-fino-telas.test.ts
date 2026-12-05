// @vitest-environment node
import { describe, expect, it } from "vitest";
import {
  isDateBefore,
  localDateTimeInputToIso,
  localDateTimeInputValue,
} from "../../src/lib/eva/business-date";
import { formatCentsForInput, parseMoneyToCents } from "../../src/lib/eva/revenda-share-view";
import { parseMoneyToCents as parseRoasMoney } from "../../src/lib/eva/roas";

describe("pente fino telas: dinheiro digitado", () => {
  it("teto da Meta: 1234.56 não vira 123.456 e o valor preenchido volta igual", () => {
    expect(parseMoneyToCents("1234.56")).toBe(123456);
    expect(parseMoneyToCents(formatCentsForInput(123456))).toBe(123456);
    expect(parseMoneyToCents(formatCentsForInput(10000))).toBe(10000);
  });

  it("ROAS: 1.500 é mil e quinhentos, 1234.56 segue decimal", () => {
    expect(parseRoasMoney("1.500")).toBe(150000);
    expect(parseRoasMoney("1.234.567")).toBe(123456700);
    expect(parseRoasMoney("1234.56")).toBe(123456);
    expect(parseRoasMoney("1.500,00")).toBe(150000);
    expect(parseRoasMoney("12.5")).toBe(1250);
  });

  it("intercompany: 1.500,00 e 1.500 são R$ 1.500, vazio é inválido", () => {
    expect(parseMoneyToCents("1.500,00")).toBe(150000);
    expect(parseMoneyToCents("1.500")).toBe(150000);
    expect(parseMoneyToCents("")).toBeNull();
    expect(parseMoneyToCents("abc")).toBeNull();
  });
});

describe("pente fino telas: datas", () => {
  it("tarefa de hoje não está atrasada; ontem está", () => {
    expect(isDateBefore("2026-11-09", "2026-11-09")).toBe(false);
    expect(isDateBefore("2026-11-08", "2026-11-09")).toBe(true);
    expect(isDateBefore("2026-11-10", "2026-11-09")).toBe(false);
    expect(isDateBefore("2026-11-08T12:00:00+00:00", "2026-11-09")).toBe(true);
    // Timestamp em UTC que já é o dia seguinte em UTC mas ainda é hoje em São Paulo.
    expect(isDateBefore("2026-11-09T01:00:00Z", "2026-11-09")).toBe(true);
    expect(isDateBefore("2026-11-10T01:00:00Z", "2026-11-10")).toBe(true);
    expect(isDateBefore("2026-11-10T01:00:00Z", "2026-11-09")).toBe(false);
    expect(isDateBefore("2026-11-09T14:00:00-03:00", "2026-11-09")).toBe(false);
  });

  it("datetime-local usa a hora local e vazio vira null", () => {
    const d = new Date(2026, 10, 9, 22, 5);
    expect(localDateTimeInputValue(d)).toBe("2026-11-09T22:05");
    expect(localDateTimeInputToIso("2026-11-09T22:05")).toBe(
      new Date(2026, 10, 9, 22, 5).toISOString(),
    );
    expect(localDateTimeInputToIso("")).toBeNull();
    expect(localDateTimeInputToIso("lixo")).toBeNull();
  });
});
