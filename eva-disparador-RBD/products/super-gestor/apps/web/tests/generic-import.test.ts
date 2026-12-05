import { describe, expect, it } from "vitest";
import { parseCsv } from "../src/components/imports/celomar/csv";
import { celomarFileSpecs } from "../src/components/imports/celomar/spec";
import { runGenericDryRun } from "../src/components/imports/generic/dry-run";
import { genericEntities } from "../src/components/imports/generic/entities";
import {
  applyMapping,
  sanitizeMapping,
  suggestMapping,
  unmappedRequired,
} from "../src/components/imports/generic/mapper";
import { presetFromRow, columnRows } from "../src/components/imports/generic/presets-api";
import { celomarPreset, celomarPresets } from "../src/components/imports/generic/presets/celomar";

const imoveis = genericEntities.imoveis;
const recebiveis = genericEntities.recebiveis;

describe("suggestMapping", () => {
  it("casa cabeçalhos por nome exato e por apelido, sem repetir coluna", () => {
    const table = parseCsv("Código;Descrição;Logradouro;Aluguel;Área\nA1;Sala;Rua X;1.500,00;40");
    const mapping = suggestMapping(imoveis, table);
    expect(mapping).toMatchObject({
      codigo: "Código",
      descricao: "Descrição",
      endereco: "Logradouro",
      valor_aluguel: "Aluguel",
      area_m2: "Área",
    });
    expect(Object.values(mapping)).toHaveLength(new Set(Object.values(mapping)).size);
  });

  it("deixa sem mapeamento o que não encontra", () => {
    const table = parseCsv("foo;bar\n1;2");
    expect(suggestMapping(imoveis, table)).toEqual({});
    expect(unmappedRequired(imoveis, {})).toEqual(["codigo", "descricao", "endereco"]);
  });

  it("valor padrão cobre campo obrigatório sem coluna", () => {
    expect(
      unmappedRequired(imoveis, { codigo: "x" }, { descricao: "Imóvel", endereco: "S/N" }),
    ).toEqual([]);
  });
});

describe("sanitizeMapping", () => {
  it("descarta colunas ausentes do arquivo e campos desconhecidos", () => {
    const table = parseCsv("Código;Descrição\nA;B");
    expect(
      sanitizeMapping(imoveis, table, {
        codigo: "Código",
        descricao: "Sumiu",
        inventado: "Código",
      }),
    ).toEqual({ codigo: "Código" });
  });
});

describe("applyMapping", () => {
  it("lê a célula mapeada e cai no valor padrão quando vazia", () => {
    const table = parseCsv("cod;desc;end\nA1;;Rua 1");
    const rows = applyMapping(
      imoveis,
      table,
      { codigo: "cod", descricao: "desc", endereco: "end" },
      { descricao: "Sem descrição" },
    );
    expect(rows).toHaveLength(1);
    expect(rows[0]?.line).toBe(2);
    expect(rows[0]?.raw).toMatchObject({
      codigo: "A1",
      descricao: "Sem descrição",
      endereco: "Rua 1",
    });
  });
});

describe("runGenericDryRun", () => {
  const csv = [
    "contrato;parcela;vencimento;valor;pago",
    "C1;1;10/11/2026;1.000,50;",
    "C1;2;10/12/2026;1.000,50;1.000,50",
    "C1;2;10/12/2026;1.000,50;",
    "C2;x;32/01/2026;abc;",
    ";3;10/01/2027;10,00;",
  ].join("\n");
  const table = parseCsv(csv);
  const mapping = suggestMapping(recebiveis, table);
  const report = runGenericDryRun({ entity: recebiveis, table, mapping });

  it("converte valores tipados em centavos e ISO", () => {
    const first = report.rows[0];
    expect(first?.ready).toBe(true);
    expect(first?.values).toMatchObject({
      numero_contrato: "C1",
      numero_parcela: 1,
      vencimento: "2026-11-10",
      valor: 100050,
      valor_pago: null,
    });
  });

  it("aponta erro por linha do arquivo, com campo", () => {
    const lines = report.issues.map((issue) => `${issue.line}:${issue.field}`);
    expect(lines).toContain("5:numero_parcela");
    expect(lines).toContain("5:vencimento");
    expect(lines).toContain("5:valor");
    expect(lines).toContain("6:numero_contrato");
  });

  it("acusa chave repetida apontando a primeira linha", () => {
    const repeated = report.issues.find((issue) => issue.line === 4);
    expect(repeated?.message).toContain("linha 3");
  });

  it("conta só linhas sem erro como prontas", () => {
    expect(report.totalRows).toBe(5);
    expect(report.readyRows).toBe(2);
    expect(report.errorRows).toBe(3);
    expect(report.rows.filter((row) => row.ready).map((row) => row.line)).toEqual([2, 3]);
  });

  it("lista obrigatórios sem coluna", () => {
    const partial = runGenericDryRun({
      entity: recebiveis,
      table,
      mapping: { numero_contrato: "contrato" },
    });
    expect(partial.unmappedRequired).toEqual(["numero_parcela", "vencimento", "valor"]);
    expect(partial.readyRows).toBe(0);
  });

  it("valida enum e documento", () => {
    const rentals = genericEntities.locacoes;
    const rentalTable = parseCsv(
      "contrato;documento;placa;inicio;valor;frequencia\nL1;123.456.789-09;ABC1D23;01/11/2026;900,00;Semanal\nL2;111;ABC1D24;01/11/2026;900,00;diaria",
    );
    const result = runGenericDryRun({
      entity: rentals,
      table: rentalTable,
      mapping: suggestMapping(rentals, rentalTable),
    });
    expect(result.rows[0]?.ready).toBe(true);
    expect(result.rows[0]?.values.periodicidade).toBe("semanal");
    expect(result.rows[1]?.issues.map((issue) => issue.field).sort()).toEqual([
      "locatario_documento",
      "periodicidade",
    ]);
  });
});

describe("preset do Celomar", () => {
  it("tem um preset por arquivo e só usa campos e colunas que existem", () => {
    expect(celomarPresets).toHaveLength(5);
    for (const preset of celomarPresets) {
      const entity = genericEntities[preset.entity];
      const fields = new Set(entity.fields.map((field) => field.key));
      const kind = preset.code.replace("celomar-", "") as keyof typeof celomarFileSpecs;
      const columns = new Set(celomarFileSpecs[kind].columns.map((column) => column.key));
      for (const [field, column] of Object.entries(preset.mapping)) {
        expect(fields.has(field), `${preset.code}: campo ${field}`).toBe(true);
        expect(columns.has(column), `${preset.code}: coluna ${column}`).toBe(true);
      }
    }
  });

  it("importa o CSV de veículos do Celomar sem erro", () => {
    const preset = celomarPreset("veiculos");
    const table = parseCsv(
      "codigo_veiculo;placa;marca;modelo;ano_fabricacao;ano_modelo;quilometragem;valor_compra\nV1;ABC1D23;Fiat;Mobi;2020;2021;45.000;32.000,00",
    );
    const report = runGenericDryRun({
      entity: genericEntities[preset.entity],
      table,
      mapping: preset.mapping,
      defaults: preset.defaults,
    });
    expect(report.errorCount).toBe(0);
    expect(report.rows[0]?.values).toMatchObject({ placa: "ABC1D23", valor_compra: 3200000 });
  });
});

describe("persistência do preset", () => {
  it("lê o preset do registro do banco e ignora entidade desconhecida", () => {
    const row = {
      id: "1",
      code: "meu",
      name: "Meu layout",
      target_entity_type: "imoveis",
      delimiter: ";",
      header_row: 1,
      configuration: { mapping: { codigo: "Cod" }, defaults: { tipo: "Sala" }, lixo: 1 },
    };
    expect(presetFromRow(row)).toEqual({
      code: "meu",
      name: "Meu layout",
      entity: "imoveis",
      mapping: { codigo: "Cod" },
      defaults: { tipo: "Sala" },
      delimiter: ";",
      headerRow: 1,
    });
    expect(presetFromRow({ ...row, target_entity_type: "outra" })).toBeUndefined();
  });

  it("gera uma linha de import_column_mappings por campo", () => {
    expect(columnRows("p1", { codigo: "Cod", descricao: "Desc" })).toEqual([
      { mapping_profile_id: "p1", source_column: "Cod", target_path: "codigo", sort_order: 0 },
      { mapping_profile_id: "p1", source_column: "Desc", target_path: "descricao", sort_order: 1 },
    ]);
  });
});
