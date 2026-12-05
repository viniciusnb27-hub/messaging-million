import { describe, expect, it } from "vitest";
import { detectDelimiter, normalizeHeader, parseCsv } from "../src/components/imports/celomar/csv";
import {
  formatCents,
  parseDate,
  parseDocument,
  parseMoneyCents,
  parsePercentBasisPoints,
  parsePlate,
  parseRenavam,
  parseChassis,
  parsePhone,
} from "../src/components/imports/celomar/parsers";

function value<T>(result: { ok: true; value: T } | { ok: false; message: string }): T {
  if (!result.ok) throw new Error(result.message);
  return result.value;
}

describe("parseMoneyCents", () => {
  it.each([
    ["1.234,56", 123456],
    ["1234,56", 123456],
    ["R$ 1.234,56", 123456],
    ["R$1.300,00", 130000],
    ["650,00", 65000],
    ["650", 65000],
    ["0,5", 50],
    ["72.000,00", 7200000],
    ["1.234", 123400],
    ["1234.5", 123450],
    ["-10,00", -1000],
  ])("converte %j para %i centavos", (input, expected) => {
    expect(value(parseMoneyCents(input))).toBe(expected);
  });

  it.each(["1,234,56", "12.34,00", "abc", "1,234", ""])("rejeita %j", (input) => {
    expect(parseMoneyCents(input).ok).toBe(false);
  });

  it("formata centavos em reais", () => {
    expect(formatCents(123456)).toBe("R$ 1.234,56");
    expect(formatCents(-4)).toBe("-R$ 0,04");
  });
});

describe("parsePercentBasisPoints", () => {
  it.each([
    ["1,99", 199],
    ["2", 200],
    ["2,5%", 250],
    [" 1 % ", 100],
    ["", 0],
  ])("converte %j para %i bp", (input, expected) => {
    expect(value(parsePercentBasisPoints(input))).toBe(expected);
  });

  it("rejeita mais de duas casas", () => {
    expect(parsePercentBasisPoints("1,999").ok).toBe(false);
  });
});

describe("parseDate", () => {
  it.each([
    ["10/04/2026", "2026-04-10"],
    ["1/4/2026", "2026-04-01"],
    ["2026-04-10", "2026-04-10"],
    ["29/02/2028", "2028-02-29"],
  ])("converte %j", (input, expected) => {
    expect(value(parseDate(input))).toBe(expected);
  });

  it.each(["31/02/2026", "2026/04/10", "10-2026", "29/02/2027", "01/01/1900"])(
    "rejeita %j",
    (input) => {
      expect(parseDate(input).ok).toBe(false);
    },
  );
});

describe("documentos e veículo", () => {
  it("aceita CPF e CNPJ válidos com ou sem pontuação", () => {
    expect(value(parseDocument("529.982.247-25"))).toEqual({ type: "CPF", value: "52998224725" });
    expect(value(parseDocument("11.222.333/0001-81"))).toEqual({
      type: "CNPJ",
      value: "11222333000181",
    });
  });

  it("rejeita dígitos verificadores errados e sequências repetidas", () => {
    expect(parseDocument("529.982.247-26").ok).toBe(false);
    expect(parseDocument("111.111.111-11").ok).toBe(false);
    expect(parseDocument("11.222.333/0001-82").ok).toBe(false);
    expect(parseDocument("1234").ok).toBe(false);
  });

  it("aceita placa antiga e Mercosul", () => {
    expect(value(parsePlate("abc-1234"))).toBe("ABC1234");
    expect(value(parsePlate("ABC1D23"))).toBe("ABC1D23");
    expect(parsePlate("AB1234").ok).toBe(false);
    expect(parsePlate("ABCD123").ok).toBe(false);
  });

  it("normaliza RENAVAM, chassi e telefone", () => {
    expect(value(parseRenavam("123456789"))).toBe("00123456789");
    expect(parseRenavam("12").ok).toBe(false);
    expect(value(parseChassis("9bwzzz377vt004251"))).toBe("9BWZZZ377VT004251");
    expect(parseChassis("9BWZZZ377VT00425O").ok).toBe(false);
    expect(value(parsePhone("+55 (41) 99999-0001"))).toBe("41999990001");
    expect(parsePhone("9999").ok).toBe(false);
  });
});

describe("parseCsv", () => {
  it("detecta o separador pelo cabeçalho", () => {
    expect(detectDelimiter("a;b;c\n1,5;2;3")).toBe(";");
    expect(detectDelimiter("a,b,c\n1;2")).toBe(",");
    expect(detectDelimiter("a\tb\n1\t2")).toBe("\t");
  });

  it("normaliza cabeçalhos com acento, espaço e maiúsculas", () => {
    expect(normalizeHeader("Código Cliente")).toBe("codigo_cliente");
    expect(normalizeHeader("\uFEFFCPF/CNPJ")).toBe("cpf_cnpj");
    expect(normalizeHeader("Nº Parcelas")).toBe("n_parcelas");
  });

  it("lê aspas, separador dentro de aspas e numera linhas", () => {
    const table = parseCsv('nome;valor\n"Silva; Filho";"1.234,56"\n\n"Linha ""2""";10\n');
    expect(table.headers).toEqual(["nome", "valor"]);
    expect(table.rows).toEqual([
      { line: 2, values: { nome: "Silva; Filho", valor: "1.234,56" } },
      { line: 4, values: { nome: 'Linha "2"', valor: "10" } },
    ]);
  });

  it("falha com aspas abertas e cabeçalho repetido", () => {
    expect(() => parseCsv('a;b\n"x;1\n')).toThrow(/Aspas/);
    expect(() => parseCsv("Nome;nome\n1;2\n")).toThrow(/repetida/);
  });
});
