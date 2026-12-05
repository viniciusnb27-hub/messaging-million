// @vitest-environment jsdom
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { describe, expect, it } from "vitest";
import type { PlatformModule } from "@yatta/tenant-config";
import celomarTenant from "../../../tenants/celomar-patrimonio.json";
import flowTenant from "../../../tenants/eva-flow.json";
import lutoTenant from "../../../tenants/luto-cruzeiro.json";
import {
  LutoImportPanel,
  issuesToCsv,
  lutoFileKinds,
  lutoTemplates,
  runLutoDryRun,
  readCsvFile,
  showLutoImport,
  type LutoFileKind,
  type LutoFiles,
  type LutoImportIssue,
} from "../src/components/imports/luto";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const TODAY = "2026-10-17";

// Os mesmos modelos que a tela oferece para download (templates/imports/luto).
function template(name: LutoFileKind): string {
  return lutoTemplates[name];
}

// Os testes rodam com apps/web como pasta atual (pnpm -C apps/web test).
function templateOnDisk(name: LutoFileKind): string {
  return readFileSync(
    resolve(process.cwd(), "../../templates/imports/luto", `${name}.csv`),
    "utf8",
  );
}

function templates(): Required<LutoFiles> {
  return Object.fromEntries(
    lutoFileKinds.map((kind) => [kind, template(kind)]),
  ) as Required<LutoFiles>;
}

const errors = (issues: LutoImportIssue[]) => issues.filter((issue) => issue.severity === "erro");
const warnings = (issues: LutoImportIssue[]) =>
  issues.filter((issue) => issue.severity === "alerta");

function simulate(overrides: LutoFiles) {
  return runLutoDryRun({ ...templates(), ...overrides }, { today: TODAY });
}

/** Troca linhas de dados de um modelo, mantendo o cabeçalho. */
function withRows(kind: LutoFileKind, rows: string[]): string {
  const [header] = template(kind).split(/\r?\n/);
  return [header, ...rows].join("\n");
}

function find(issues: LutoImportIssue[], file: LutoFileKind, line: number, column?: string) {
  return issues.filter(
    (issue) => issue.file === file && issue.line === line && (!column || issue.column === column),
  );
}

describe("modelos da carteira da Luto", () => {
  it("os modelos oficiais passam sem erro nem alerta", () => {
    const report = runLutoDryRun(templates(), { today: TODAY });
    expect(report.issues).toEqual([]);
    expect(report.totals).toEqual({
      families: 3,
      readyFamilies: 3,
      lives: 7,
      telemedicineLives: 2,
      activeContracts: 2,
      openCents: 3000,
      overdueCents: 2000,
    });
    const family = report.families.find((item) => item.code === "FAM-001");
    expect(family).toMatchObject({
      holderName: "Ana Paula Exemplo",
      holderCpfMasked: "***.***.***-05",
      dependents: 2,
      lives: 3,
      telemedicineLives: 2,
      paidInstallments: 2,
      openInstallments: 0,
      overdueInstallments: 1,
      openCents: 2000,
      ready: true,
    });
    expect(family?.contracts[0]).toMatchObject({
      number: "CT-0001",
      planName: "Plano Exemplo Familiar com Telemedicina",
      status: "ATIVO",
      monthlyCents: 2000,
      sellerName: "Vendedora Exemplo Um",
    });
    // Contrato cancelado não soma em aberto.
    expect(report.families.find((item) => item.code === "FAM-003")).toMatchObject({
      openCents: 0,
      paidInstallments: 1,
    });
  });

  it("os modelos que a tela oferece são os mesmos arquivos do repositório", () => {
    for (const kind of lutoFileKinds) expect(template(kind)).toBe(templateOnDisk(kind));
  });

  it("os modelos usam ponto e vírgula, datas dd/mm/aaaa e só dados fictícios", () => {
    for (const kind of lutoFileKinds) {
      const content = template(kind);
      expect(content.split("\n")[0]).toContain(";");
      expect(content).not.toMatch(/\d{4}-\d{2}-\d{2}/);
      const emails = content.match(/[\w.+-]+@[\w.-]+/g) ?? [];
      for (const email of emails) expect(email).toMatch(/@example\.com$/);
      // Telefones claramente fictícios, que não pertencem a ninguém.
      const phones = content.match(/\(\d{2}\) ?\d{4,5}-\d{4}/g) ?? [];
      for (const phone of phones) expect(phone).toMatch(/^\(41\) 90000-\d{4}$/);
    }
    expect(template("planos")).toContain("EXEMPLO");
  });

  it("a prévia nunca mostra o CPF aberto", () => {
    const report = runLutoDryRun(templates(), { today: TODAY });
    const json = JSON.stringify(report);
    for (const cpf of ["39053344705", "84761230940", "21548607371", "63402918722"]) {
      expect(json).not.toContain(cpf);
    }
  });
});

describe("campos", () => {
  it("confere CPF: dígito, CNPJ no lugar de CPF e zero apagado pelo Excel", () => {
    const report = simulate({
      titulares: withRows("titulares", [
        "FAM-001;Ana Paula Exemplo;390.533.447-06;12/03/1968;;;;;;;;;;",
        "FAM-002;Roberto Carlos Exemplo;11.222.333/0001-81;25/07/1941;;;;;;;;;;",
        "FAM-003;Luciana Ferreira Exemplo;456789103;03/11/1980;;;;;;;;;;",
      ]),
      dependentes: "",
    });
    expect(find(report.issues, "titulares", 2, "cpf")[0]?.message).toContain(
      "dígitos verificadores",
    );
    expect(find(report.issues, "titulares", 3, "cpf")[0]?.message).toContain("CNPJ");
    const padded = find(report.issues, "titulares", 4, "cpf");
    expect(padded).toHaveLength(1);
    expect(padded[0]?.severity).toBe("alerta");
    // A família com titular inválido continua na prévia e na contagem, marcada como não pronta.
    expect(report.totals.families).toBe(3);
    expect(report.totals.readyFamilies).toBe(1);
    const byCode = Object.fromEntries(report.families.map((family) => [family.code, family]));
    expect(byCode["FAM-001"]).toMatchObject({
      holderName: "Ana Paula Exemplo",
      holderCpfMasked: "CPF com erro",
      holderOk: false,
      ready: false,
    });
    expect(byCode["FAM-002"]?.ready).toBe(false);
    expect(byCode["FAM-003"]).toMatchObject({ holderOk: true, ready: true });
    // Os contratos da família continuam ligados a ela.
    expect(byCode["FAM-001"]?.contracts.map((contract) => contract.number)).toEqual(["CT-0001"]);
  });

  it("as mensagens de CPF não repetem o número digitado", () => {
    const report = simulate({
      titulares: withRows("titulares", [
        "FAM-001;Ana Paula Exemplo;390.533.447-06;12/03/1968;;;;;;;;;;",
        "FAM-002;Roberto Carlos Exemplo;11.222.333/0001-81;25/07/1941;;;;;;;;;;",
        "FAM-003;Luciana Ferreira Exemplo;2154860737;03/11/1980;;;;;;;;;;",
      ]),
    });
    const text = JSON.stringify(report) + issuesToCsv(report.issues);
    for (const raw of ["390.533.447-06", "39053344706", "11.222.333/0001-81", "11222333000181"]) {
      expect(text).not.toContain(raw);
    }
    expect(find(report.issues, "titulares", 2, "cpf")[0]?.message).toContain("final 06");
  });

  it("linha de titular sem código de família também entra na contagem", () => {
    const report = simulate({
      titulares: withRows("titulares", [
        "FAM-001;Ana Paula Exemplo;390.533.447-05;12/03/1968;;;;;;;;;;",
        "FAM-002;Roberto Carlos Exemplo;84761230940;25/07/1941;;;;;;;;;;",
        "FAM-003;Luciana Ferreira Exemplo;215.486.073-71;03/11/1980;;;;;;;;;;",
        ";Pessoa Sem Codigo Exemplo;;01/01/1970;;;;;;;;;;",
      ]),
    });
    expect(report.totals).toMatchObject({ families: 4, readyFamilies: 3 });
    const loose = report.families.find((family) => family.code.includes("linha 5"));
    expect(loose).toMatchObject({ ready: false, holderOk: false, errors: 2 });
  });

  it("confere datas, valores, multa acima de 2% e cancelamento sem data", () => {
    const report = simulate({
      titulares: withRows("titulares", [
        "FAM-001;Ana Paula Exemplo;390.533.447-05;31/02/1968;;;;;;;;;;",
        "FAM-002;Roberto Carlos Exemplo;84761230940;25/07/2030;;;;;;;;;;",
        "FAM-003;Luciana Ferreira Exemplo;215.486.073-71;03/11/1980;;;;;;;;;;",
      ]),
      contratos: withRows("contratos", [
        "CT-0001;FAM-001;PLANO-EX-2;10/01/2023;10;ATIVO;;VEN-001;;BOLETO;3%;1,5;",
        "CT-0002;FAM-002;PLANO-EX-1;05/06/2021;40;ATIVO;;VEN-002;;PIX;;;",
        "CT-0003;FAM-003;PLANO-EX-1;15/03/2024;15;CANCELADO;;VEN-001;;CARNE;;;",
      ]),
      mensalidades: withRows("mensalidades", ["CT-0001;10/2026;10/10/2026;12,3,4;;;;"]),
    });
    expect(find(report.issues, "titulares", 2, "data_nascimento")[0]?.message).toContain(
      "inexistente",
    );
    expect(find(report.issues, "titulares", 3, "data_nascimento")[0]?.message).toContain("futuro");
    expect(errors(find(report.issues, "contratos", 2, "multa_atraso"))).toHaveLength(1);
    expect(warnings(find(report.issues, "contratos", 2, "juros_mora_mensal"))).toHaveLength(1);
    expect(errors(find(report.issues, "contratos", 3, "dia_vencimento"))).toHaveLength(1);
    expect(errors(find(report.issues, "contratos", 4, "data_cancelamento"))).toHaveLength(1);
    expect(errors(find(report.issues, "mensalidades", 2, "valor"))).toHaveLength(1);
    expect(report.totals.readyFamilies).toBe(0);
  });

  it("aceita titular nascido antes de 1950 e valores com ou sem R$", () => {
    const report = simulate({
      mensalidades: withRows("mensalidades", [
        "CT-0002;10/2026;05/10/2026;R$ 10,00;10;04/10/2026;pix;",
      ]),
    });
    expect(errors(report.issues)).toEqual([]);
  });
});

describe("vínculos e duplicidade", () => {
  it("liga dependente, contrato, mensalidade e vendedor às outras planilhas", () => {
    const report = simulate({
      dependentes: withRows("dependentes", ["FAM-999;Dependente Solto;;01/01/2000;FILHO;;;;"]),
      contratos: withRows("contratos", [
        "CT-0001;FAM-001;PLANO-NAO-EXISTE;10/01/2023;10;ATIVO;;VEN-001;;;;;",
        "CT-0002;FAM-002;PLANO-EX-1;05/06/2021;5;ATIVO;;VEN-404;;;;;",
        "CT-0004;FAM-404;PLANO-EX-1;05/06/2021;5;ATIVO;;;;;;;",
      ]),
      mensalidades: withRows("mensalidades", ["CT-9999;10/2026;10/10/2026;20,00;;;;"]),
    });
    expect(find(report.issues, "dependentes", 2, "codigo_familia")[0]?.message).toContain(
      "FAM-999",
    );
    expect(find(report.issues, "contratos", 2, "codigo_plano")[0]?.message).toContain(
      "PLANO-NAO-EXISTE",
    );
    expect(find(report.issues, "contratos", 3, "codigo_vendedor")[0]?.message).toContain("VEN-404");
    expect(find(report.issues, "contratos", 4, "codigo_familia")[0]?.message).toContain("FAM-404");
    expect(find(report.issues, "mensalidades", 2, "numero_contrato")[0]?.message).toContain(
      "CT-9999",
    );
    // FAM-003 ficou sem contrato: alerta, não erro.
    expect(warnings(report.issues).some((issue) => issue.family === "FAM-003")).toBe(true);
    const ready = Object.fromEntries(report.families.map((item) => [item.code, item.ready]));
    expect(ready).toEqual({ "FAM-001": false, "FAM-002": false, "FAM-003": true });
  });

  it("acusa códigos, CPFs, contratos e competências repetidos", () => {
    const report = simulate({
      titulares: withRows("titulares", [
        "FAM-001;Ana Paula Exemplo;390.533.447-05;12/03/1968;;;;;;;;;;",
        "FAM-001;Outra Pessoa Exemplo;215.486.073-71;03/11/1980;;;;;;;;;;",
        "FAM-002;Roberto Carlos Exemplo;390.533.447-05;25/07/1941;;;;;;;;;;",
      ]),
      dependentes: withRows("dependentes", [
        "FAM-001;Mesmo CPF da Titular;390.533.447-05;20/08/1966;CONJUGE;;;;",
        "FAM-001;Julia Exemplo;;14/02/2015;FILHA;;;;",
        "FAM-001;Julia Exemplo;;14/02/2015;FILHA;;;;",
      ]),
      contratos: withRows("contratos", [
        "CT-0001;FAM-001;PLANO-EX-2;10/01/2023;10;ATIVO;;;;;;;",
        "CT-0001;FAM-001;PLANO-EX-2;10/01/2023;10;ATIVO;;;;;;;",
      ]),
      mensalidades: withRows("mensalidades", [
        "CT-0001;10/2026;10/10/2026;20,00;;;;",
        "CT-0001;;10/10/2026;20,00;;;;",
      ]),
      vendedores: withRows("vendedores", [
        "VEN-001;Vendedora Exemplo Um;;;;;ATIVO",
        "VEN-001;Vendedora Repetida;;;;;ATIVO",
      ]),
    });
    expect(errors(find(report.issues, "titulares", 3, "codigo_familia"))).toHaveLength(1);
    expect(errors(find(report.issues, "titulares", 4, "cpf"))).toHaveLength(1);
    expect(find(report.issues, "dependentes", 2, "cpf")[0]?.message).toContain("titular");
    expect(errors(find(report.issues, "dependentes", 4, "nome"))).toHaveLength(1);
    expect(errors(find(report.issues, "contratos", 3, "numero_contrato"))).toHaveLength(1);
    expect(find(report.issues, "mensalidades", 3)[0]?.message).toContain("10/2026");
    expect(errors(find(report.issues, "vendedores", 3, "codigo_vendedor"))).toHaveLength(1);
  });

  it("avisa limite de dependentes e telemedicina fora do plano", () => {
    const report = simulate({
      dependentes: withRows("dependentes", [
        "FAM-002;Helena Exemplo;702.815.394-05;02/09/1945;CONJUGE;SIM;SIM;;",
        "FAM-002;Filho Um Exemplo;;01/01/1990;FILHO;;;;",
        "FAM-002;Filho Dois Exemplo;;01/01/1992;FILHO;;;;",
      ]),
    });
    expect(errors(report.issues)).toEqual([]);
    expect(warnings(report.issues).some((issue) => issue.message.includes("aceita até 2"))).toBe(
      true,
    );
    expect(find(report.issues, "dependentes", 2, "cobertura_telemedicina")).toHaveLength(1);
  });
});

describe("arquivos e cabeçalhos", () => {
  it("erro no arquivo inteiro deixa todas as famílias não prontas", () => {
    const report = simulate({ vendedores: "codigo_vendedor\nVEN-001" });
    expect(errors(find(report.issues, "vendedores", 1, "nome"))).toHaveLength(1);
    expect(report.fileErrorCount).toBe(1);
    expect(report.totals).toMatchObject({ families: 3, readyFamilies: 0 });
    expect(report.families.every((family) => family.errors === 0 && !family.ready)).toBe(true);
  });

  it("contrato repetido em outra família não leva as mensalidades para ela", () => {
    const report = simulate({
      contratos: withRows("contratos", [
        "CT-0001;FAM-001;PLANO-EX-2;10/01/2023;10;ATIVO;;VEN-001;;BOLETO;;;",
        "CT-0001;FAM-002;PLANO-EX-1;05/06/2021;5;ATIVO;;VEN-002;;PIX;;;",
      ]),
      mensalidades: withRows("mensalidades", ["CT-0001;10/2026;10/10/2026;valor;;;;"]),
    });
    expect(errors(find(report.issues, "contratos", 3, "numero_contrato"))).toHaveLength(1);
    expect(find(report.issues, "mensalidades", 2, "valor")[0]?.family).toBe("FAM-001");
  });

  it("exige titulares.csv e planos.csv quando há contratos", () => {
    const report = runLutoDryRun({ contratos: template("contratos") }, { today: TODAY });
    expect(errors(report.issues).map((issue) => issue.file)).toEqual(
      expect.arrayContaining(["titulares", "planos"]),
    );
    expect(report.families).toEqual([]);
  });

  it("aceita cabeçalho com acentos e apelidos e avisa coluna desconhecida", () => {
    const report = simulate({
      vendedores: [
        "Código Vendedor;Nome Completo;Comissão",
        "VEN-001;Vendedora Exemplo Um;5",
        "VEN-002;Vendedor Exemplo Dois;5",
      ].join("\n"),
    });
    expect(errors(report.issues)).toEqual([]);
    expect(find(report.issues, "vendedores", 1, "Comissão")).toHaveLength(1);
  });

  it("aponta coluna obrigatória faltando na linha do cabeçalho", () => {
    const report = simulate({ planos: "codigo_plano;nome_plano\nPLANO-EX-1;Plano" });
    expect(errors(find(report.issues, "planos", 1, "valor_mensal"))).toHaveLength(1);
  });

  it("lê CSV salvo pelo Excel (UTF-8 com BOM e quebra de linha do Windows)", () => {
    const excel = String.fromCharCode(0xfeff) + template("titulares").replace(/\r?\n/g, "\r\n");
    const report = simulate({ titulares: excel });
    expect(report.issues).toEqual([]);
    expect(report.families).toHaveLength(3);
  });

  it("titulares.csv vazio é erro", () => {
    const report = simulate({ titulares: "" });
    expect(errors(find(report.issues, "titulares", 1))[0]?.message).toContain("titulares.csv");
  });

  it("gera o relatório de erros em CSV sem abrir brecha para fórmula", () => {
    const csv = issuesToCsv([
      { file: "titulares", line: 3, column: "=cmd", severity: "erro", message: 'texto; "x"' },
    ]);
    expect(csv.split("\r\n")[1]).toBe('ERRO;titulares.csv;3;\'=cmd;;;"texto; ""x"""');
  });
});

describe("quem vê o painel", () => {
  const modulesOf = (tenant: { modules: string[] }) => (module: PlatformModule) =>
    tenant.modules.includes(module);

  it("só a Cruzeiro do Sul (CRUZEIRO_LIFE) ou quem tem funeral_assistance", () => {
    expect(showLutoImport(modulesOf(lutoTenant), lutoTenant.product.commercialProductCode)).toBe(
      true,
    );
    expect(
      showLutoImport(modulesOf(celomarTenant), celomarTenant.product.commercialProductCode),
    ).toBe(false);
    expect(showLutoImport(modulesOf(flowTenant), flowTenant.product.commercialProductCode)).toBe(
      false,
    );
    expect(showLutoImport((module) => module === "funeral_assistance")).toBe(true);
    expect(showLutoImport((module) => module === "telemedicine")).toBe(false);
    expect(showLutoImport(() => false, "CRUZEIRO_LIFE")).toBe(true);
  });
});

describe("leitura do arquivo enviado", () => {
  it("lê CSV UTF-8 sem aviso", async () => {
    const result = await readCsvFile(new Blob(["nome\nJosé"]));
    expect(result).toEqual({ content: "nome\nJosé" });
  });

  it("lê CSV salvo em ANSI (Windows-1252) e avisa", async () => {
    // "José" em Windows-1252: o "é" é o byte 0xE9.
    const bytes = new Uint8Array([0x6e, 0x6f, 0x6d, 0x65, 0x0a, 0x4a, 0x6f, 0x73, 0xe9]);
    const result = await readCsvFile(new Blob([bytes]));
    expect(result.content).toBe("nome\nJosé");
    expect(result.notice).toContain("UTF-8");
  });
});

describe("LutoImportPanel", () => {
  it("oferece os seis modelos e simula sem gravar", async () => {
    const container = document.createElement("div");
    document.body.appendChild(container);
    const root = createRoot(container);
    act(() => root.render(createElement(LutoImportPanel, { today: TODAY })));

    const links = Array.from(container.querySelectorAll<HTMLAnchorElement>("a[download]"));
    expect(links.map((link) => link.getAttribute("download"))).toEqual(
      lutoFileKinds.map((kind) => `${kind}.csv`),
    );
    const button = Array.from(container.querySelectorAll("button")).find((item) =>
      item.textContent?.includes("Simular carteira"),
    );
    expect(button?.disabled).toBe(true);

    for (const kind of lutoFileKinds) {
      const input = container.querySelector<HTMLInputElement>(
        `input[aria-label="Arquivo ${kind}.csv"]`,
      );
      const file = new File([template(kind)], `${kind}.csv`, { type: "text/csv" });
      Object.defineProperty(input, "files", { value: [file], configurable: true });
      await act(async () => {
        input?.dispatchEvent(new Event("change", { bubbles: true }));
        await new Promise((resolve) => setTimeout(resolve, 10));
      });
      // A escolha é limpa para que o mesmo arquivo, corrigido, possa ser enviado de novo.
      expect(input?.value).toBe("");
    }
    await act(async () => {
      button?.click();
    });
    expect(container.textContent).toContain("Nenhum erro ou alerta");
    expect(container.textContent).toContain("3 de 3");
    expect(container.textContent).toContain("Ana Paula Exemplo");
    expect(container.textContent).toContain("***.***.***-05");
    expect(container.textContent).not.toContain("390.533.447-05");
    expect(container.textContent).toContain("Gravação ainda não liberada");

    act(() => root.unmount());
    container.remove();
  });
});
