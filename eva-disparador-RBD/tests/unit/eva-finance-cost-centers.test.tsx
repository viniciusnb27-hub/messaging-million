import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  costCenterErrorMessage,
  currentMonthInSaoPaulo,
  normalizeCostCenterConfig,
  normalizeCostCenterResult,
  parsePercentToBps,
  validateAllocationDraft,
} from "@/lib/eva/v11/finance-cost-centers";

const state = vi.hoisted(() => ({
  config: null as unknown,
  configError: null as Error | null,
  result: null as unknown,
  commands: [] as Array<{ name: string; args: Record<string, unknown> }>,
}));

vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: ({ name }: { name: string }) => {
    if (name === "eva_finance_cost_center_config") {
      return state.configError
        ? { isLoading: false, isError: true, isSuccess: false, error: state.configError }
        : { isLoading: false, isError: false, isSuccess: true, data: state.config };
    }
    return { isLoading: false, isError: false, isSuccess: true, data: state.result };
  },
  callEvaV11Command: (name: string, args: Record<string, unknown>) => {
    state.commands.push({ name, args });
    return Promise.resolve({});
  },
}));

vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

const { FinanceCostCentersSection } =
  await import("@/pages/v11/finance-workspace/FinanceCostCentersSection");

const config = {
  enabled: false,
  centers: [
    {
      id: "c-corp",
      code: "corporativo",
      name: "Corporativo / Infra compartilhada",
      active: true,
      productKeys: [],
    },
    {
      id: "c-tele",
      code: "telemedicina",
      name: "Telemedicina (MobiMedical)",
      active: true,
      productKeys: ["mobi_telemedicina_pessoal"],
    },
  ],
  allocations: [
    { supplierKey: "infra_github", centerId: "c-corp", shareBps: 7000 },
    { supplierKey: "infra_github", centerId: "c-tele", shareBps: 3000 },
  ],
  supplierKeys: ["infra_github", "lsx_invoice"],
  products: [{ productKey: "mobi_telemedicina_pessoal", name: "Telemedicina pessoal" }],
};

const result = {
  enabled: false,
  month: "2026-09-01",
  centers: [
    {
      id: "c-corp",
      code: "corporativo",
      name: "Corporativo / Infra compartilhada",
      active: true,
      revenueCents: 0,
      deductionsCents: 0,
      costCents: 7001,
      marginCents: -7001,
      marginBps: null,
      payableCount: 1,
    },
    {
      id: "c-tele",
      code: "telemedicina",
      name: "Telemedicina (MobiMedical)",
      active: true,
      revenueCents: "50000",
      deductionsCents: 0,
      costCents: 3000,
      marginCents: 47000,
      marginBps: 9400,
      payableCount: 1,
    },
  ],
  unassigned: { revenueCents: 7000, deductionsCents: 0, costCents: 700, payableCount: 1 },
  dre: {
    grossRevenueCents: 57000,
    deductionsCents: 0,
    directCostsCents: 0,
    operatingExpensesCents: 10701,
  },
};

function renderSection() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <FinanceCostCentersSection empresaId="empresa-1" />
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  state.config = config;
  state.configError = null;
  state.result = result;
  state.commands = [];
});
afterEach(() => cleanup());

describe("centros de custo: regras da tela", () => {
  it("converte porcentagem em basis points", () => {
    expect(parsePercentToBps("33,33")).toBe(3333);
    expect(parsePercentToBps("100")).toBe(10000);
    expect(parsePercentToBps("100,01")).toBeNull();
    expect(parsePercentToBps("abc")).toBeNull();
  });

  it("só aceita rateio que soma 100%", () => {
    expect(validateAllocationDraft({ a: "50", b: "30" }).error).toMatch(/precisa somar 100%/);
    const ok = validateAllocationDraft({ a: "50", b: "30", c: "20", d: "" });
    expect(ok.error).toBeNull();
    expect(ok.shares).toEqual([
      { centerId: "a", shareBps: 5000 },
      { centerId: "b", shareBps: 3000 },
      { centerId: "c", shareBps: 2000 },
    ]);
    expect(validateAllocationDraft({}).error).toMatch(/ao menos um centro/);
  });

  it("normaliza a configuração com fornecedores sem rateio", () => {
    const view = normalizeCostCenterConfig(config);
    expect(view.suppliers.map((s) => [s.key, s.totalBps])).toEqual([
      ["infra_github", 10000],
      ["lsx_invoice", 0],
    ]);
    expect(view.suppliers[0].label).toBe("GitHub");
  });

  it("normaliza o resultado e soma só os centros", () => {
    const view = normalizeCostCenterResult(result);
    expect(view.totals).toEqual({ revenueCents: 50000, costCents: 10001, marginCents: 39999 });
    expect(view.unassigned.costCents).toBe(700);
    expect(normalizeCostCenterResult(null).centers).toEqual([]);
  });

  it("traduz erro do banco para português", () => {
    expect(costCenterErrorMessage(new Error("cost_allocation_sum_invalid"))).toBe(
      "O rateio precisa somar 100%.",
    );
    expect(costCenterErrorMessage(new Error("boom"))).toMatch(/Tente novamente/);
  });

  it("usa o mês de São Paulo", () => {
    expect(currentMonthInSaoPaulo(new Date("2026-11-01T02:00:00Z"))).toBe("2026-10");
  });
});

describe("centros de custo: tela", () => {
  it("mostra lucro e custo por negócio e o que ficou sem centro", () => {
    renderSection();
    expect(screen.getByText("Lucro e custo por negócio")).toBeTruthy();
    expect(screen.getAllByText("Telemedicina (MobiMedical)").length).toBeGreaterThan(0);
    expect(screen.getByText(/Rateio automático desligado/)).toBeTruthy();
    expect(screen.getByText(/Corporativo \/ Infra compartilhada 70%/)).toBeTruthy();
    expect(screen.getByText("Sem rateio: a conta fica sem centro")).toBeTruthy();
  });

  it("oferece criar os centros padrão quando não há nenhum", async () => {
    state.config = { ...config, centers: [] };
    renderSection();
    fireEvent.click(screen.getByRole("button", { name: "Criar centros padrão" }));
    await waitFor(() =>
      expect(state.commands[0]).toEqual({
        name: "eva_finance_cost_center_setup_defaults",
        args: { p_empresa_id: "empresa-1" },
      }),
    );
  });

  it("bloqueia salvar rateio que não fecha 100%", async () => {
    renderSection();
    fireEvent.click(screen.getAllByRole("button", { name: "Ajustar rateio" })[0]);
    fireEvent.change(screen.getByLabelText("Corporativo / Infra compartilhada (%)"), {
      target: { value: "60" },
    });
    expect(screen.getByRole("status").textContent).toMatch(/precisa somar 100%/);
    expect((screen.getByRole("button", { name: "Salvar" }) as HTMLButtonElement).disabled).toBe(
      true,
    );
    fireEvent.change(screen.getByLabelText("Telemedicina (MobiMedical) (%)"), {
      target: { value: "40" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar" }));
    await waitFor(() =>
      expect(state.commands[0]).toEqual({
        name: "eva_finance_cost_allocation_set",
        args: {
          p_empresa_id: "empresa-1",
          p_supplier_key: "infra_github",
          p_shares: [
            { centerId: "c-corp", shareBps: 6000 },
            { centerId: "c-tele", shareBps: 4000 },
          ],
        },
      }),
    );
  });

  it("explica que só a Diretoria vê, sem erro técnico", () => {
    state.configError = new Error("revenda_owner_required");
    renderSection();
    expect(screen.getByText("Só a Diretoria vê e ajusta o resultado por negócio.")).toBeTruthy();
  });
});
