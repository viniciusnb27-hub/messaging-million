import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  runCelomarDryRun,
  splitHistoricalSchedule,
} from "../src/components/imports/celomar/validate";
import type { CelomarFiles, ImportIssue } from "../src/components/imports/celomar/types";

const TODAY = "2026-10-17";

function template(name: string): string {
  return readFileSync(
    new URL(`../../../templates/imports/celomar/${name}.csv`, import.meta.url),
    "utf8",
  );
}

function templates(): Required<CelomarFiles> {
  return {
    clientes: template("clientes"),
    veiculos: template("veiculos"),
    vendas: template("vendas"),
    parcelas: template("parcelas"),
    locacoes: template("locacoes"),
  };
}

function errors(issues: ImportIssue[]) {
  return issues.filter((issue) => issue.severity === "erro");
}

function warnings(issues: ImportIssue[]) {
  return issues.filter((issue) => issue.severity === "alerta");
}

const CLIENTES = [
  "codigo_cliente;nome;cpf_cnpj;telefone;email",
  "C1;Cliente Um;529.982.247-25;41999990001;um@example.com",
  "C2;Empresa Dois Ltda;11.222.333/0001-81;4133330002;",
  "C3;Motorista Tres;111.444.777-35;41977770003;",
].join("\n");

const VEICULOS = [
  "codigo_veiculo;placa;marca;modelo;ano_fabricacao;ano_modelo",
  "V1;ABC1D23;Chevrolet;Onix;2021;2022",
  "V2;BRA2E19;Fiat;Argo;2022;2023",
  "V3;QWE4R56;Hyundai;HB20;2020;2021",
].join("\n");

const VENDAS_HEADER =
  "numero_contrato;codigo_cliente;codigo_veiculo;data_venda;valor_venda;valor_entrada;valor_financiado;taxa_juros_mensal;numero_parcelas;data_primeira_parcela;periodicidade";

describe("modelos de exemplo", () => {
  const report = runCelomarDryRun(templates(), { today: TODAY });

  it("passam na simulação sem erros nem alertas", () => {
    expect(errors(report.issues)).toEqual([]);
    expect(warnings(report.issues)).toEqual([]);
    expect(report.files.clientes).toEqual({ present: true, rows: 4, rowsWithErrors: 0 });
    expect(report.files.parcelas.rows).toBe(29);
    expect(report.ready.map((bundle) => bundle.number)).toEqual([
      "VDA-0001",
      "VDA-0002",
      "LOC-0001",
      "LOC-0002",
    ]);
  });

  it("monta a venda com Tabela Price e o histórico como veio", () => {
    const sale = report.ready.find((bundle) => bundle.number === "VDA-0001");
    expect(sale?.kind).toBe("VEHICLE_SALE");
    expect(sale?.customer).toMatchObject({ documentType: "CPF", document: "52998224725" });
    expect(sale?.vehicle).toMatchObject({ plate: "ABC1D23", renavam: "12345678900" });
    expect(sale?.sale).toEqual({
      saleDate: "2026-03-05",
      salePriceCents: 7_200_000,
      downPaymentCents: 1_200_000,
      financedPrincipalCents: 6_000_000,
      declaredInstallmentCount: 12,
      firstDueDate: "2026-04-10",
      frequency: "MONTHLY",
    });
    expect(sale?.terms).toEqual({
      financingMonthlyRateBasisPoints: 199,
      amortizationMethod: "PRICE",
      lateFeeBasisPoints: 200,
      lateInterestMonthlyBasisPoints: 100,
      graceDays: 0,
    });
    const items = sale?.installments ?? [];
    expect(items).toHaveLength(12);
    expect(items.every((item) => item.amountCents === 567_009)).toBe(true);
    expect(items[5]).toMatchObject({ paidAmountCents: 578_500, paidAt: "2026-09-15" });
    expect(items[6]).toMatchObject({ paidAmountCents: 0 });
    expect(items[6]?.paidAt).toBeUndefined();
    // 12 x 5.670,09 contra 6.804.112 da Tabela Price do domínio: 4 centavos de arredondamento.
    expect(sale?.scheduleDifferenceCents).toBe(-4);
    expect(items.reduce((sum, item) => sum + item.principalCents, 0)).toBe(6_000_000);
    expect(items[0]).toMatchObject({ principalCents: 447_609, interestCents: 119_400 });
    expect(
      items.every((item) => item.principalCents + item.interestCents === item.amountCents),
    ).toBe(true);
  });

  it("monta locações semanais com motorista e sem histórico", () => {
    const withHistory = report.ready.find((bundle) => bundle.number === "LOC-0001");
    expect(withHistory?.rental).toMatchObject({
      weeklyAmountCents: 65_000,
      securityDepositCents: 130_000,
      firstDueDate: "2026-09-01",
      platform: "UBER",
    });
    expect(withHistory?.driver).toBeUndefined();
    expect(withHistory?.terms.financingMonthlyRateBasisPoints).toBe(0);
    expect(withHistory?.installments[5]).toMatchObject({
      amountCents: 65_000,
      paidAmountCents: 30_000,
      interestCents: 0,
    });

    const company = report.ready.find((bundle) => bundle.number === "LOC-0002");
    expect(company?.customer.documentType).toBe("CNPJ");
    expect(company?.driver).toMatchObject({ code: "CLI-004", documentType: "CPF" });
    expect(company?.installments).toEqual([]);
  });

  it("resume a prévia por contrato", () => {
    const preview = Object.fromEntries(report.agreements.map((item) => [item.number, item]));
    expect(preview["VDA-0001"]).toMatchObject({
      installments: 12,
      paidInstallments: 6,
      overdueInstallments: 1,
      situation: "EM_ATRASO",
      ready: true,
    });
    expect(preview["VDA-0002"]).toMatchObject({ paidInstallments: 2, overdueInstallments: 1 });
    expect(preview["LOC-0001"]).toMatchObject({
      paidInstallments: 5,
      overdueInstallments: 2,
      paidCents: 5 * 65_000 + 30_000,
    });
    expect(preview["LOC-0002"]?.situation).toBe("SEM_CRONOGRAMA");
  });
});

describe("validação por linha", () => {
  it("aponta CPF, placa, data e valor inválidos com arquivo, linha e coluna", () => {
    const report = runCelomarDryRun(
      {
        clientes: [
          "codigo_cliente;nome;cpf_cnpj;telefone",
          "C1;Cliente Um;529.982.247-26;41999990001",
        ].join("\n"),
        veiculos: [
          "codigo_veiculo;placa;marca;modelo;ano_fabricacao;ano_modelo",
          "V1;AB12345;Fiat;Uno;2020;2020",
        ].join("\n"),
        vendas: [
          VENDAS_HEADER,
          "X1;C1;V1;31/02/2026;1,234,56;0;10.000,00;0;10;10/01/2026;MENSAL",
        ].join("\n"),
      },
      { today: TODAY },
    );
    const found = errors(report.issues).map((issue) => [issue.file, issue.line, issue.column]);
    expect(found).toEqual(
      expect.arrayContaining([
        ["clientes", 2, "cpf_cnpj"],
        ["veiculos", 2, "placa"],
        ["vendas", 2, "data_venda"],
        ["vendas", 2, "valor_venda"],
        ["vendas", 2, "codigo_cliente"],
        ["vendas", 2, "codigo_veiculo"],
      ]),
    );
    expect(report.ready).toEqual([]);
    expect(report.agreements[0]).toMatchObject({ number: "X1", ready: false });
    expect(report.files.clientes.rowsWithErrors).toBe(1);
  });

  it("rejeita duplicidades de cliente, documento, placa, contrato e parcela", () => {
    const report = runCelomarDryRun(
      {
        clientes: [
          CLIENTES,
          "C1;Cliente Repetido;390.533.447-05;41999990009;",
          "C9;Mesmo CPF;529.982.247-25;41999990010;",
        ].join("\n"),
        veiculos: [VEICULOS, "V9;ABC-1D23;Fiat;Mobi;2020;2020"].join("\n"),
        vendas: [
          VENDAS_HEADER,
          "A1;C1;V1;01/01/2026;10.000,00;0;10.000,00;0;2;10/02/2026;MENSAL",
          "A1;C1;V2;01/01/2026;10.000,00;0;10.000,00;0;2;10/02/2026;MENSAL",
        ].join("\n"),
        parcelas: [
          "numero_contrato;numero_parcela;vencimento;valor;valor_pago;data_pagamento",
          "A1;1;10/02/2026;5.000,00;5.000,00;10/02/2026",
          "A1;1;10/03/2026;5.000,00;;",
        ].join("\n"),
      },
      { today: TODAY },
    );
    const messages = errors(report.issues).map(
      (issue) => `${issue.file}:${issue.line}:${issue.message}`,
    );
    expect(messages).toEqual(
      expect.arrayContaining([
        expect.stringMatching(/^clientes:5:codigo_cliente C1 repetido/),
        expect.stringMatching(/^clientes:6:CPF repetido: já usado pelo cliente C1/),
        expect.stringMatching(/^veiculos:5:placa repetido: já usado pelo veículo V1/),
        expect.stringMatching(/^vendas:3:numero_contrato A1 repetido \(vendas.csv, linha 2\)/),
        expect.stringMatching(/^parcelas:3:Parcela 1 do contrato A1 repetida/),
      ]),
    );
    expect(report.ready).toEqual([]);
  });

  it("aceita diferença de arredondamento e alerta divergência maior sem bloquear", () => {
    const vendas = [
      VENDAS_HEADER,
      "R1;C1;V1;01/01/2026;10.000,00;0;10.000,00;0;3;10/02/2026;MENSAL",
      "R2;C2;V2;01/01/2026;10.000,00;0;10.000,00;0;3;10/02/2026;MENSAL",
    ].join("\n");
    const parcelas = [
      "numero_contrato;numero_parcela;vencimento;valor;valor_pago;data_pagamento",
      "R1;1;10/02/2026;3.333,33;3.333,33;10/02/2026",
      "R1;2;10/03/2026;3.333,33;;",
      "R1;3;10/04/2026;3.333,33;;",
      "R2;1;10/02/2026;3.500,00;;",
      "R2;2;10/03/2026;3.500,00;;",
      "R2;3;10/04/2026;3.500,00;;",
    ].join("\n");
    const report = runCelomarDryRun(
      { clientes: CLIENTES, veiculos: VEICULOS, vendas, parcelas },
      { today: TODAY },
    );
    expect(errors(report.issues)).toEqual([]);
    const alerts = warnings(report.issues).filter((issue) => issue.file === "vendas");
    expect(alerts).toHaveLength(1);
    expect(alerts[0]).toMatchObject({ contract: "R2", line: 3 });
    expect(alerts[0]?.message).toMatch(
      /difere do valor financiado \(R\$ 10\.000,00\) em R\$ 500,00/,
    );
    const r1 = report.ready.find((bundle) => bundle.number === "R1");
    const r2 = report.ready.find((bundle) => bundle.number === "R2");
    expect(r1?.scheduleDifferenceCents).toBe(-1);
    // Importado como veio, sem recalcular.
    expect(r2?.installments.map((item) => item.amountCents)).toEqual([350_000, 350_000, 350_000]);
  });

  it("valida pagamento, contrato inexistente, entrada maior que a venda e juros semanais", () => {
    const report = runCelomarDryRun(
      {
        clientes: CLIENTES,
        veiculos: VEICULOS,
        vendas: [
          VENDAS_HEADER,
          "P1;C1;V1;01/01/2026;10.000,00;2.000,00;9.000,00;0;2;10/02/2026;MENSAL",
          "P2;C2;V2;01/01/2026;10.000,00;0;10.000,00;1,5;4;10/02/2026;SEMANAL",
          "P3;C1;V3;01/01/2026;10.000,00;0;10.000,00;0;2;10/02/2026;MENSAL",
        ].join("\n"),
        parcelas: [
          "numero_contrato;numero_parcela;vencimento;valor;valor_pago;data_pagamento",
          "P3;1;10/02/2026;5.000,00;5.000,00;",
          "P3;2;10/03/2026;5.000,00;;20/10/2026",
          "ZZ;1;10/03/2026;5.000,00;;",
        ].join("\n"),
      },
      { today: TODAY },
    );
    const byLine = errors(report.issues).map((issue) => [issue.file, issue.line, issue.message]);
    expect(byLine).toEqual(
      expect.arrayContaining([
        ["vendas", 2, expect.stringMatching(/passa do valor da venda/)],
        ["vendas", 3, expect.stringMatching(/só valem para venda mensal/)],
        ["vendas", 4, expect.stringMatching(/Parcelas com erro em parcelas.csv \(linhas 2, 3\)/)],
        ["parcelas", 2, expect.stringMatching(/Informe data_pagamento/)],
        ["parcelas", 3, expect.stringMatching(/Informe valor_pago/)],
        ["parcelas", 3, expect.stringMatching(/é futura/)],
        ["parcelas", 4, expect.stringMatching(/Contrato ZZ não está em vendas.csv/)],
      ]),
    );
    expect(report.ready).toEqual([]);
  });

  it("valida locações: motorista de empresa e semanas retroativas", () => {
    const header =
      "numero_contrato;codigo_cliente;codigo_veiculo;codigo_motorista;data_inicio;valor_semanal;caucao;data_primeira_cobranca";
    const report = runCelomarDryRun(
      {
        clientes: CLIENTES,
        veiculos: VEICULOS,
        locacoes: [
          header,
          "L1;C2;V1;;01/10/2026;600,00;1.200,00;20/10/2026",
          "L2;C1;V2;C2;01/10/2026;600,00;;20/10/2026",
          "L3;C1;V3;;01/08/2026;600,00;;01/08/2026",
        ].join("\n"),
      },
      { today: TODAY },
    );
    const byLine = errors(report.issues).map((issue) => [issue.line, issue.message]);
    expect(byLine).toEqual([
      [2, expect.stringMatching(/Locação para empresa exige codigo_motorista/)],
      [3, expect.stringMatching(/Motorista precisa ser pessoa física/)],
      [4, expect.stringMatching(/semanas retroativas/)],
    ]);
  });

  it("exige colunas obrigatórias e os arquivos de que os contratos dependem", () => {
    const report = runCelomarDryRun(
      { vendas: "numero_contrato;codigo_cliente\nA;B\n" },
      { today: TODAY },
    );
    const messages = errors(report.issues).map((issue) => issue.message);
    expect(messages).toEqual(
      expect.arrayContaining([
        expect.stringMatching(/faltam as colunas obrigatórias codigo_veiculo, data_venda/),
        expect.stringMatching(/Envie clientes.csv/),
        expect.stringMatching(/Envie veiculos.csv/),
      ]),
    );
    expect(runCelomarDryRun({}, { today: TODAY }).errorCount).toBe(1);
  });

  it("aceita cabeçalhos do Excel com acentos e separador vírgula", () => {
    const clientes =
      'Código Cliente,Nome,CPF/CNPJ,Telefone\nC1,"Silva, João",529.982.247-25,41999990001\n';
    const report = runCelomarDryRun(
      {
        clientes,
        veiculos: VEICULOS.split("\n").slice(0, 2).join("\n"),
        vendas: [
          VENDAS_HEADER,
          "A1;C1;V1;01/01/2026;10.000,00;0;10.000,00;0;2;10/11/2026;MENSAL",
        ].join("\n"),
      },
      { today: TODAY },
    );
    expect(errors(report.issues)).toEqual([]);
    expect(report.ready[0]?.customer.name).toBe("Silva, João");
    expect(report.agreements[0]?.situation).toBe("SEM_CRONOGRAMA");
  });
});

describe("splitHistoricalSchedule", () => {
  it("separa juros pelo saldo devedor sem alterar o valor das parcelas", () => {
    const rows = [1, 2, 3].map((sequence) => ({
      sequence,
      dueDate: `2026-0${sequence + 1}-10`,
      amountCents: 34_000,
      paidAmountCents: 0,
    }));
    const split = splitHistoricalSchedule(100_000, 100, rows);
    expect(split.map((item) => item.amountCents)).toEqual([34_000, 34_000, 34_000]);
    expect(split.map((item) => item.interestCents)).toEqual([1_000, 670, 330]);
    expect(split.reduce((sum, item) => sum + item.principalCents, 0)).toBe(100_000);
  });

  it("limita juros ao valor da parcela e não amortiza além do saldo", () => {
    const split = splitHistoricalSchedule(1_000, 5_000, [
      { sequence: 1, dueDate: "2026-01-10", amountCents: 100, paidAmountCents: 0 },
      { sequence: 2, dueDate: "2026-02-10", amountCents: 5_000, paidAmountCents: 0 },
    ]);
    expect(split[0]).toMatchObject({ principalCents: 0, interestCents: 100 });
    expect(split[1]).toMatchObject({ principalCents: 1_000, interestCents: 4_000 });
  });
});
