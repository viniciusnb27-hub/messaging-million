// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const runtime = vi.hoisted(() => ({
  vehicles: true,
  /** Empresa de planos (módulo funerário), como a Luto. */
  plans: false,
  tradeName: "Celomar Patrimônio e Recebíveis",
}));

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: {
      slug: "celomar",
      organization: { tradeName: runtime.tradeName },
      branding: { shortName: "Parceiro" },
    },
    modules: ["notifications"],
    loading: false,
    hasModule: (module: string) => {
      if (module === "vehicle_sales" || module === "vehicle_rentals") return runtime.vehicles;
      if (module === "funeral_assistance" || module === "telemedicine") return runtime.plans;
      return true;
    },
  }),
}));

const { CollectionCadenceCard } =
  await import("../src/components/collection/CollectionCadenceCard");
const api = await import("../src/components/collection/collection-cadence-api");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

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

describe("collection-cadence-api", () => {
  it("converte a resposta do banco e monta o comando de gravação", () => {
    const config = api.mapCollectionCadence(
      {
        settings: {
          enabled: true,
          timezone: "America/Sao_Paulo",
          sendWindowStartHour: 8,
          sendWindowEndHour: 20,
          requireWhatsappOptIn: false,
          portalBaseUrl: null,
          resolvedPortalBaseUrl: "https://cliente.celomar.yatta.app.br",
          customized: true,
        },
        steps: [
          {
            cadenceKind: "INSTALLMENT",
            stepCode: "D_PLUS_15",
            offsetDays: 15,
            action: "MANUAL_REVIEW",
            channels: [],
            templateCode: null,
            enabled: true,
            sortOrder: 5,
          },
          { cadenceKind: "INVALID", offsetDays: 1, action: "NOTIFY" },
        ],
      },
      "org-1",
    );
    expect(config.steps).toHaveLength(1);
    expect(config.settings.requireWhatsappOptIn).toBe(false);
    expect(config.resolvedPortalBaseUrl).toBe("https://cliente.celomar.yatta.app.br");
    expect(api.buildSaveCollectionCadenceInput(config).steps[0]).toEqual({
      cadenceKind: "INSTALLMENT",
      stepCode: "D_PLUS_15",
      offsetDays: 15,
      action: "MANUAL_REVIEW",
      channels: [],
      templateCode: null,
      enabled: true,
    });
  });

  it("descreve o deslocamento em português", () => {
    expect(api.offsetLabel(-3)).toBe("3 dias antes");
    expect(api.offsetLabel(0)).toBe("No dia do vencimento");
    expect(api.offsetLabel(1)).toBe("1 dia depois");
  });
});

describe("CollectionCadenceCard", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    runtime.vehicles = true;
    runtime.plans = false;
    runtime.tradeName = "Celomar Patrimônio e Recebíveis";
    api.resetMockCollectionCadence();
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderCard(expected = "Parcelas de venda") {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <CollectionCadenceCard />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain(expected));
  }

  it("mostra a régua padrão do Celomar", async () => {
    await renderCard();
    const rows = container.querySelectorAll(".collection-table tbody tr");
    expect(rows).toHaveLength(7);
    expect(container.textContent).toContain("3 dias antes");
    expect(container.textContent).toContain("15 dias depois");
    expect(container.textContent).toContain("Aluguel semanal");
    expect(buttonByText(container, "Salvar régua").disabled).toBe(true);
  });

  it("mostra a mensagem com valor e link da segunda via, sem nome completo", async () => {
    await renderCard();
    await act(async () => buttonByText(container, "Ver mensagem").click());
    const preview = container.querySelector(".collection-preview")?.textContent ?? "";
    expect(preview).toContain("Olá, Maria!");
    expect(preview).not.toContain("Silva");
    expect(preview).toContain("R$ 1.500,00");
    expect(preview).toContain("/segunda-via");
    expect(preview).toContain("Celomar Patrimônio e Recebíveis");
  });

  it("sem veículos usa nomes neutros e o nome da própria organização", async () => {
    runtime.vehicles = false;
    runtime.tradeName = "Luto Cruzeiro do Sul";
    await renderCard("Cobranças semanais");
    const text = container.textContent ?? "";
    expect(text).not.toMatch(/parcelas de venda|aluguel semanal|aluguel:|celomar|ve[ií]culo/i);
    expect(text).toContain("parcelas dos contratos");
    await act(async () => buttonByText(container, "Ver mensagem").click());
    const preview = container.querySelector(".collection-preview")?.textContent ?? "";
    expect(preview).toContain("Luto Cruzeiro do Sul");
    expect(preview).not.toMatch(/celomar/i);
  });

  it("empresa de planos vê as mensalidades do plano, desligadas até o dono aprovar", async () => {
    runtime.vehicles = false;
    runtime.plans = true;
    runtime.tradeName = "Luto Cruzeiro do Sul";
    await renderCard("Mensalidades do plano");
    const text = container.textContent ?? "";
    expect(text).toContain("mensalidades do plano da família");
    expect(text).toContain("Para sozinha quando a mensalidade é paga");
    expect(text).toContain("Desligada até a aprovação do dono");
    expect(text).toContain("Dias pendentes do cliente");
    expect(text).toContain("Desligado até o dono aprovar");
    expect(text).not.toMatch(/parcela|ve[ií]culo|aluguel|celomar|cobranças semanais/i);
    expect(container.querySelectorAll(".collection-table tbody tr")).toHaveLength(5);
    expect(() => buttonByText(container, "Adicionar passo")).toThrow();
    await act(async () => buttonByText(container, "Ver mensagem").click());
    const preview = container.querySelector(".collection-preview")?.textContent ?? "";
    expect(preview).toContain("Texto pendente do cliente");
  });

  it("empresa de planos grava só o funcionamento, sem mexer nos passos", async () => {
    runtime.vehicles = false;
    runtime.plans = true;
    runtime.tradeName = "Luto Cruzeiro do Sul";
    await renderCard("Mensalidades do plano");
    const start = container.querySelectorAll<HTMLSelectElement>(".collection-fieldset select")[0];
    await act(async () => {
      start.value = "9";
      start.dispatchEvent(new Event("change", { bubbles: true }));
    });
    await act(async () => buttonByText(container, "Salvar régua").click());
    await waitFor(() => expect(buttonByText(container, "Salvar régua").disabled).toBe(true));
    const stored = await api.fetchCollectionCadence("demo:celomar");
    expect(stored.settings.sendWindowStartHour).toBe(9);
    expect(stored.planCadence?.steps).toHaveLength(5);
    expect(api.buildSaveCollectionSettingsInput(stored)).not.toHaveProperty("steps");
  });

  it("converte a régua das mensalidades sem texto de outro negócio", () => {
    const plan = api.mapPlanCadence({
      approvedByOwner: true,
      steps: [
        {
          stepCode: "VENCE_HOJE",
          offsetDays: 0,
          action: "NOTIFY",
          channels: ["WHATSAPP"],
          templateCode: "PLAN_DUE_TODAY",
          enabled: true,
          configuredEnabled: true,
          pending: [],
          sortOrder: 1,
        },
        { stepCode: "SEM_ACAO", action: "OUTRA" },
      ],
      messages: {
        PLAN_DUE_TODAY: { whatsapp: "A mensalidade do plano vence hoje", email: "Sua parcela" },
      },
    });
    expect(plan?.steps).toHaveLength(1);
    expect(plan?.steps[0]).toMatchObject({ offsetDays: 0, enabled: true });
    expect(plan?.messages.PLAN_DUE_TODAY).toEqual({
      subject: null,
      whatsapp: "A mensalidade do plano vence hoje",
      email: null,
    });
    expect(api.mapPlanCadence(undefined)).toBeNull();
    expect(api.mapCollectionCadence({}, "org-1").planCadence).toBeNull();
  });

  it("desliga um passo e grava a régua do parceiro", async () => {
    await renderCard();
    const toggle = container.querySelector<HTMLInputElement>(
      'input[aria-label="Ativar passo: Parcelas de venda, 1 dia depois"]',
    );
    expect(toggle).not.toBeNull();
    await act(async () => toggle?.click());
    const save = buttonByText(container, "Salvar régua");
    expect(save.disabled).toBe(false);
    await act(async () => save.click());
    await waitFor(() => expect(buttonByText(container, "Salvar régua").disabled).toBe(true));
    const stored = await api.fetchCollectionCadence("demo:celomar");
    expect(stored.customized).toBe(true);
    expect(stored.steps.find((step) => step.stepCode === "D_PLUS_1")?.enabled).toBe(false);
    expect(stored.steps).toHaveLength(7);
  });

  it("bloqueia janela de envio invertida", async () => {
    await renderCard();
    const selects = container.querySelectorAll<HTMLSelectElement>(".collection-fieldset select");
    const start = selects[0];
    await act(async () => {
      start.value = "21";
      start.dispatchEvent(new Event("change", { bubbles: true }));
    });
    expect(container.querySelector('[role="alert"]')?.textContent).toContain("janela de envio");
  });
});
