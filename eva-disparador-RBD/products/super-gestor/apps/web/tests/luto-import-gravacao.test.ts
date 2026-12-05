// @vitest-environment jsdom
// Frente H25 / L25: gravação da carteira da Luto. Os dados são os modelos
// fictícios da L10. Roda no modo demonstração (sem servidor).
import { act, createElement } from "react";
import { createRoot } from "react-dom/client";
import { beforeEach, describe, expect, it } from "vitest";
import {
  LutoImportPanel,
  analyzeLutoFiles,
  approveAndCommitLutoPortfolio,
  buildLutoFamilies,
  lutoFileKinds,
  lutoTemplates,
  resetMockLutoImport,
  runLutoDryRun,
  stageLutoPortfolio,
  type LutoFiles,
} from "../src/components/imports/luto";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const TODAY = "2026-10-17";

function templates(): Required<LutoFiles> {
  return Object.fromEntries(
    lutoFileKinds.map((kind) => [kind, lutoTemplates[kind]]),
  ) as Required<LutoFiles>;
}

beforeEach(() => resetMockLutoImport());

describe("famílias para a gravação", () => {
  it("leva só as famílias prontas, com contratos, mensalidades, plano e vendedor", () => {
    const files = templates();
    const { report, portfolio } = analyzeLutoFiles(files, { today: TODAY });
    expect(report).toEqual(runLutoDryRun(files, { today: TODAY }));
    const families = buildLutoFamilies(report, portfolio);
    expect(families.map((family) => family.familyCode)).toEqual(["FAM-001", "FAM-002", "FAM-003"]);
    const first = families[0];
    if (!first) throw new Error("sem família");
    expect(first.holder).toMatchObject({ name: "Ana Paula Exemplo", phone: "41900000001" });
    expect(first.address).toMatchObject({
      street: "Rua das Flores Exemplo",
      city: "Cidade Exemplo",
      state: "PR",
    });
    expect(first.dependents).toHaveLength(2);
    expect(first.dependents[1]).toMatchObject({ name: "Julia Exemplo", includedAt: "2023-01-10" });
    expect(Object.keys(first.dependents[1] ?? {})).not.toContain("cpf");
    expect(first.contracts[0]).toMatchObject({
      number: "CT-0001",
      status: "ATIVO",
      monthlyCents: 2000,
      dueDay: 10,
      plan: { code: "PLANO-EX-2", graceDays: 0, includesTelemedicine: true },
      seller: { code: "VEN-001", name: "Vendedora Exemplo Um", active: true },
    });
    expect(first.contracts[0]?.installments).toHaveLength(3);
    expect(families[2]?.contracts[0]).toMatchObject({
      status: "CANCELADO",
      cancellationDate: "2026-02-20",
    });
  });

  it("família com erro fica de fora", () => {
    const files = templates();
    files.titulares = files.titulares.replace("390.533.447-05", "390.533.447-00");
    const { report, portfolio } = analyzeLutoFiles(files, { today: TODAY });
    expect(buildLutoFamilies(report, portfolio).map((family) => family.familyCode)).toEqual([
      "FAM-002",
      "FAM-003",
    ]);
  });

  it("o relatório da simulação continua sem CPF aberto", () => {
    const { report } = analyzeLutoFiles(templates(), { today: TODAY });
    expect(JSON.stringify(report)).not.toContain("39053344705");
  });
});

describe("fluxo de gravação (demonstração)", () => {
  it("prepara, aprova com opções desligadas e grava; reenviar não duplica", async () => {
    const files = templates();
    const { report, portfolio } = analyzeLutoFiles(files, { today: TODAY });
    const job = await stageLutoPortfolio({ tenantSlug: "luto-teste", files, report, portfolio });
    expect(job).toMatchObject({ status: "STAGED", families: 3, contracts: 3, conflicts: 0 });
    const committed = await approveAndCommitLutoPortfolio({
      tenantSlug: "luto-teste",
      job,
      options: { createFutureBilling: false, releaseOpenInstallments: false },
    });
    expect(committed.status).toBe("COMMITTED");
    expect(committed.summary).toMatchObject({ familiesImported: 3, contractsImported: 3 });

    const again = await stageLutoPortfolio({ tenantSlug: "luto-teste", files, report, portfolio });
    expect(again.items.map((item) => item.status)).toEqual([
      "ALREADY_IMPORTED",
      "ALREADY_IMPORTED",
      "ALREADY_IMPORTED",
    ]);
  });
});

describe("LutoImportPanel com o tenant", () => {
  it("botão Gravar pede aprovação antes de gravar", async () => {
    const container = document.createElement("div");
    document.body.appendChild(container);
    const root = createRoot(container);
    act(() =>
      root.render(createElement(LutoImportPanel, { today: TODAY, tenantSlug: "luto-teste" })),
    );

    for (const kind of lutoFileKinds) {
      const input = container.querySelector<HTMLInputElement>(
        `input[aria-label="Arquivo ${kind}.csv"]`,
      );
      const file = new File([lutoTemplates[kind]], `${kind}.csv`, { type: "text/csv" });
      Object.defineProperty(input, "files", { value: [file], configurable: true });
      await act(async () => {
        input?.dispatchEvent(new Event("change", { bubbles: true }));
        await new Promise((resolve) => setTimeout(resolve, 10));
      });
    }
    const button = (text: string) =>
      Array.from(container.querySelectorAll("button")).find((item) =>
        item.textContent?.includes(text),
      );
    await act(async () => {
      button("Simular carteira")?.click();
    });
    expect(container.textContent).not.toContain("Gravação ainda não liberada");
    await act(async () => {
      button("Gravar carteira")?.click();
      await new Promise((resolve) => setTimeout(resolve, 10));
    });
    expect(container.textContent).toContain("Aguardando aprovação");
    const approve = button("Aprovar e gravar");
    expect(approve?.disabled).toBe(true);
    const boxes = Array.from(
      container.querySelectorAll<HTMLInputElement>('input[type="checkbox"]'),
    );
    expect(boxes.map((box) => box.checked)).toEqual([false, false, false]);
    await act(async () => {
      boxes[2]?.click();
    });
    await act(async () => {
      button("Aprovar e gravar")?.click();
      await new Promise((resolve) => setTimeout(resolve, 10));
    });
    expect(container.textContent).toContain("Carteira gravada");
    expect(container.textContent).not.toContain("390.533.447-05");

    act(() => root.unmount());
    container.remove();
  });
});
