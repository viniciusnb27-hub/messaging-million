// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { act, type ReactElement } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { resetDemoCounterparties } from "../src/data/portfolio-data";
import type * as AssetOperations from "../src/lib/asset-operations";
import { resetMockPaymentSettings, setPaymentGateway } from "../src/lib/payment-settings";

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const CELOMAR_MODULES = new Set([
  "dashboard",
  "customers",
  "catalog",
  "contracts",
  "billing",
  "assets",
  "vehicle_sales",
  "vehicle_rentals",
  "asset_expenses",
  "receivable_schedules",
  "integrations",
]);

const invokeAssetOperation = vi.hoisted(() => vi.fn());

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    hasModule: (module: string) => CELOMAR_MODULES.has(module),
    tenant: {
      slug: "celomar-patrimonio",
      product: { commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS" },
      payments: { gateway: "ASAAS" },
    },
  }),
}));

vi.mock("../src/lib/asset-operations", async (importOriginal) => ({
  ...(await importOriginal<typeof AssetOperations>()),
  invokeAssetOperation,
}));

import { ContractsPage } from "../src/pages/ContractsPage";
import { CustomerCreatePage } from "../src/pages/CustomerCreatePage";
import { CustomersPage } from "../src/pages/CustomersPage";
import { FinancePage } from "../src/pages/FinancePage";

/** Textos do Luto Cruzeiro que não podem aparecer nas telas de veículos. */
const LUTO_CONTENT =
  /Cruzeiro Life|funer[aá]|Telemedicina|Fam[ií]lia|Dependente|Vendedor|benef[ií]cio|Integração financeira pendente/i;

let root: Root | undefined;
let container: HTMLDivElement;

async function render(element: ReactElement, path = "/") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  container = document.createElement("div");
  document.body.appendChild(container);
  root = createRoot(container);
  await act(async () => {
    root?.render(
      <QueryClientProvider client={client}>
        <MemoryRouter initialEntries={[path]}>
          <Routes>
            <Route path={path} element={element} />
            <Route path="/clientes" element={<p>Lista de clientes</p>} />
          </Routes>
        </MemoryRouter>
      </QueryClientProvider>,
    );
  });
}

async function waitForText(text: string) {
  for (let attempt = 0; attempt < 60; attempt += 1) {
    if (container.textContent?.includes(text)) return;
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 25));
    });
  }
  throw new Error(`Texto não apareceu: ${text}\n${container.textContent ?? ""}`);
}

function setValue(element: HTMLInputElement | HTMLSelectElement, value: string) {
  const prototype =
    element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(
    new Event(element instanceof HTMLSelectElement ? "change" : "input", {
      bubbles: true,
    }),
  );
}

function field(name: string) {
  const element = container.querySelector<HTMLInputElement | HTMLSelectElement>(`[name="${name}"]`);
  if (!element) throw new Error(`Campo ${name} não encontrado`);
  return element;
}

beforeEach(() => {
  invokeAssetOperation.mockReset();
  invokeAssetOperation.mockResolvedValue({ ok: true });
  resetDemoCounterparties();
  resetMockPaymentSettings();
});

afterEach(() => {
  act(() => root?.unmount());
  root = undefined;
  container.remove();
});

describe("telas do perfil de veículos (Celomar, modo mock)", () => {
  it("Clientes lista contrapartes PF/PJ com saldo e atraso, sem a base de famílias", async () => {
    await render(<CustomersPage />, "/clientes");
    await waitForText("Carlos Almeida");
    const text = container.textContent ?? "";
    expect(text).toContain("Carteira de clientes");
    expect(text).toContain("Empresa Exemplo Ltda.");
    expect(text).toContain("Pedro Santos");
    expect(text).toContain("CPF ***.***.***-82");
    expect(text).toContain("CNPJ **.***.***/****-37");
    expect(text).toContain("(41) 9****-0182");
    for (const header of ["Contratos ativos", "Saldo em aberto", "Dias de atraso", "Situação"]) {
      expect(text).toContain(header);
    }
    expect(text).toContain("R$ 34.046,67");
    expect(text).toContain("10 dias");
    expect(text).toContain("Em atraso");
    expect(text).not.toMatch(LUTO_CONTENT);
    const newCustomer = [...container.querySelectorAll("a")].find((link) =>
      link.textContent?.includes("Novo cliente"),
    );
    expect(newCustomer?.getAttribute("href")).toBe("/clientes/novo");
    expect(text).not.toContain("Nova contraparte");
  });

  it("Novo cliente abre o cadastro de contraparte e envia endereço e CNH", async () => {
    await render(<CustomerCreatePage />, "/clientes/novo");
    const text = container.textContent ?? "";
    expect(text).not.toMatch(LUTO_CONTENT);
    expect(text).toContain("Número da CNH");

    await act(async () => {
      setValue(field("displayName"), "Motorista Teste");
      setValue(field("identifier"), "529.982.247-25");
      setValue(field("billingPhone"), "(41) 99999-0000");
      setValue(field("postalCode"), "80010-000");
      setValue(field("street"), "Rua XV de Novembro");
      setValue(field("number"), "100");
      setValue(field("district"), "Centro");
      setValue(field("city"), "Curitiba");
      setValue(field("state"), "PR");
      setValue(field("driverLicenseNumber"), "01234567890");
    });
    await act(async () => {
      container
        .querySelector("form")
        ?.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
    });
    await waitForText("Lista de clientes");

    expect(invokeAssetOperation).toHaveBeenCalledWith(
      "upsert-counterparty",
      "celomar-patrimonio",
      expect.objectContaining({
        displayName: "Motorista Teste",
        identifier: "52998224725",
        billingPhone: "41999990000",
        postalCode: "80010000",
        street: "Rua XV de Novembro",
        number: "100",
        complement: "",
        district: "Centro",
        city: "Curitiba",
        state: "PR",
        driverLicenseNumber: "01234567890",
      }),
    );
  });

  it("Contratos lista vendas e locações com status em português e botão da minuta", async () => {
    await render(<ContractsPage />, "/contratos");
    await waitForText("VDA-000151");
    const text = container.textContent ?? "";
    for (const value of ["VDA-000150", "LOC-V-000030", "LOC-V-000028", "Chevrolet Onix 2022"]) {
      expect(text).toContain(value);
    }
    expect(text).toContain("Venda de veículo");
    expect(text).toContain("Locação de veículo");
    expect(text).toContain("Parcelada");
    expect(text).toContain("Semanal");
    expect(text).toContain("R$ 58.000,00");
    expect(text).toContain("Concluído");
    expect(text).toContain("Em atraso");
    expect(text).not.toMatch(/\b(ACTIVE|OVERDUE|COMPLETED|INSTALLMENT|WEEKLY)\b/);
    expect(text).not.toMatch(LUTO_CONTENT);
    expect(text).not.toContain("Criar rascunho");
    const buttons = [...container.querySelectorAll("button")].map((button) =>
      button.getAttribute("aria-label"),
    );
    expect(buttons.filter((label) => label?.includes("compra e venda"))).toHaveLength(2);
    expect(buttons.filter((label) => label?.includes("contrato de locação"))).toHaveLength(2);
  });

  it("Financeiro resume os recebíveis de veículos e avisa o gateway Asaas", async () => {
    await render(<FinancePage />, "/financeiro");
    await waitForText("Recebíveis de veículos");
    await waitForText("Recebimentos pelo Asaas");
    const text = container.textContent ?? "";
    expect(text).toContain("Sandbox (testes)");
    expect(text).toContain("A chave de API do Asaas ainda não foi cadastrada");
    expect(text).toContain("Em atraso");
    expect(text).toContain("Vence em 7 dias");
    expect(text).toContain("Carlos Almeida");
    expect(text).toContain("Hyundai HB20 2022");
    expect(text).not.toContain("Manual (sem gateway)");
    expect(text).not.toContain("Faturas e cobranças");
    expect(text).not.toMatch(LUTO_CONTENT);
  });

  it("Financeiro avisa o recebimento manual quando o parceiro escolheu esse gateway", async () => {
    await setPaymentGateway({
      organizationId: "demo:celomar-patrimonio",
      gateway: "MANUAL",
      asaasEnvironment: "SANDBOX",
    });
    await render(<FinancePage />, "/financeiro");
    await waitForText("Recebimentos: Manual (sem gateway)");
    const text = container.textContent ?? "";
    expect(text).not.toContain("Asaas");
    expect(text).not.toMatch(LUTO_CONTENT);
  });
});
