import { describe, expect, it } from "vitest";
import { parseDelimited, rowsToObjects } from "../src/csv.js";
import { validateImport } from "../src/validate.js";

describe("importer", () => {
  it("parses quoted delimiters", () => {
    const rows = parseDelimited('name;city\n"Pessoa; Teste";Curitiba\n');
    expect(rowsToObjects(rows)[0]?.name).toBe("Pessoa; Teste");
  });

  it("validates customer template", () => {
    const report = validateImport(
      "customers",
      "external_id;full_name;cpf;birth_date;phone;email;street;number;neighborhood;city;state;postal_code\nA1;Cliente Teste;00000000000;1980-01-01;41999999999;teste@example.com;;;;Curitiba;PR;80000000\n",
    );
    expect(report.invalidRows).toBe(0);
  });
});
