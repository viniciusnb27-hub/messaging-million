// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import {
  CelomarImportPanel,
  celomarTemplates,
  resetMockCelomarImport,
  type CelomarFileKind,
} from "../src/components/imports/celomar";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const TODAY = "2026-10-17";

// Os mesmos modelos que a tela oferece para download (templates/imports/celomar).
function template(name: CelomarFileKind): string {
  return celomarTemplates[name];
}

async function waitFor(assertion: () => void, timeout = 3000) {
  const started = Date.now();
  for (;;) {
    try {
      assertion();
      return;
    } catch (error) {
      if (Date.now() - started > timeout) throw error;
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 25));
      });
    }
  }
}

function buttonByText(container: HTMLElement, text: string): HTMLButtonElement {
  const button = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!button) throw new Error(`Botão "${text}" não encontrado`);
  return button;
}

async function upload(container: HTMLElement, fileName: string, content: string) {
  const input = container.querySelector<HTMLInputElement>(
    `input[aria-label="Arquivo ${fileName}"]`,
  );
  if (!input) throw new Error(`Campo ${fileName} não encontrado`);
  const file = new File([content], fileName, { type: "text/csv" });
  Object.defineProperty(input, "files", { value: [file], configurable: true });
  await act(async () => {
    input.dispatchEvent(new Event("change", { bubbles: true }));
  });
  await waitFor(() => expect(container.textContent).toContain(fileName));
}

describe("CelomarImportPanel", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    resetMockCelomarImport();
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
  });

  it("oferece os cinco modelos para download", () => {
    act(() => root.render(<CelomarImportPanel tenantSlug="celomar" today={TODAY} />));
    const links = Array.from(container.querySelectorAll<HTMLAnchorElement>("a[download]"));
    expect(links.map((link) => link.getAttribute("download"))).toEqual([
      "clientes.csv",
      "veiculos.csv",
      "vendas.csv",
      "parcelas.csv",
      "locacoes.csv",
    ]);
    expect(decodeURIComponent(links[0]?.href ?? "")).toContain("codigo_cliente;nome;cpf_cnpj");
    expect(buttonByText(container, "Simular importação").disabled).toBe(true);
  });

  it("simula, mostra a prévia e importa sem duplicar no reenvio", async () => {
    act(() => root.render(<CelomarImportPanel tenantSlug="celomar" today={TODAY} />));
    for (const name of ["clientes", "veiculos", "vendas", "parcelas", "locacoes"] as const) {
      await upload(container, `${name}.csv`, template(name));
    }

    await act(async () => {
      buttonByText(container, "Simular importação").click();
    });
    expect(container.textContent).toContain("Nenhum erro ou alerta");
    expect(container.textContent).toContain("4 de 4");
    expect(container.textContent).toContain("VDA-0001");
    expect(container.textContent).toContain("João da Silva Exemplo");
    expect(container.textContent).toContain("6 de 12");

    await act(async () => {
      buttonByText(container, "Importar 4 contratos").click();
    });
    await waitFor(() => expect(container.textContent).toContain("Importação concluída"));
    expect(container.textContent).toContain("4 importados, 0 já existiam");

    await act(async () => {
      buttonByText(container, "Simular importação").click();
    });
    await act(async () => {
      buttonByText(container, "Importar 4 contratos").click();
    });
    await waitFor(() => expect(container.textContent).toContain("0 importados, 4 já existiam"));
  });

  it("mostra erros por linha e exige revisar alertas antes de importar", async () => {
    act(() => root.render(<CelomarImportPanel tenantSlug="celomar" today={TODAY} />));
    await upload(container, "clientes.csv", template("clientes"));
    await upload(container, "veiculos.csv", template("veiculos"));
    await upload(
      container,
      "vendas.csv",
      template("vendas").replace("VDA-0002;CLI-003;VEI-002", "VDA-0002;CLI-999;VEI-002"),
    );
    await upload(
      container,
      "parcelas.csv",
      template("parcelas").replace(
        "VDA-0001;12;10/03/2027;5.670,09",
        "VDA-0001;12;10/03/2027;5.900,00",
      ),
    );

    await act(async () => {
      buttonByText(container, "Simular importação").click();
    });
    expect(container.textContent).toContain("Cliente CLI-999 não está em clientes.csv.");
    expect(container.textContent).toContain("Soma das parcelas");
    const importButton = buttonByText(container, "Importar 1 contratos");
    expect(importButton.disabled).toBe(true);

    const checkbox = container.querySelector<HTMLInputElement>('input[type="checkbox"]');
    await act(async () => {
      checkbox?.click();
    });
    expect(buttonByText(container, "Importar 1 contratos").disabled).toBe(false);
  });
});
