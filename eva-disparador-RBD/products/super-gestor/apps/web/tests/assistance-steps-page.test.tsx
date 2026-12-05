// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Frente J3: etapas da assistência funeral e tolerância de atraso, com o
// banco conectado. Só administrador (canConfigure). Dados fictícios.
const ORG = "a3000000-0000-4000-8000-0000000000a3";

const state = vi.hoisted(() => ({ canConfigure: true, error: null as null | object }));

const rpc = vi.fn((name: string, _args: { input: Record<string, unknown> }) => {
  if (name === "assistance_context") {
    return Promise.resolve({
      data: {
        organizationId: ORG,
        moduleEnabled: true,
        canRead: true,
        canWrite: true,
        canAuthorizeException: state.canConfigure,
        canConfigure: state.canConfigure,
        settings: { overdueToleranceDays: null, pendingClient: true },
        benefits: [],
        providers: [],
        steps: [
          {
            code: "RECEBER_CHAMADO",
            name: "Receber o chamado",
            description: "Registrar quem chamou.",
            position: 1,
            required: true,
            pendingClient: true,
          },
          {
            code: "CONFERIR_DOCUMENTOS",
            name: "Conferir documentos",
            description: null,
            position: 2,
            required: true,
            pendingClient: true,
          },
        ],
      },
      error: null,
    });
  }
  if (state.error) return Promise.resolve({ data: null, error: state.error });
  return Promise.resolve({ data: { organizationId: ORG }, error: null });
});

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));
vi.mock("../src/lib/supabase", () => ({ supabase: { rpc } }));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro", product: { commercialProductCode: "CRUZEIRO_LIFE" } },
    loading: false,
    hasModule: () => true,
  }),
}));

const { AssistanceStepsPage } = await import("../src/pages/AssistanceStepsPage");
const { stepCodeFromName, parseTolerance } = await import("../src/lib/assistance-config");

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
        await new Promise((resolve) => setTimeout(resolve, 20));
      });
    }
  }
}

function button(container: HTMLElement, text: string): HTMLButtonElement {
  const found = Array.from(container.querySelectorAll("button")).find(
    (item) => item.textContent?.includes(text) || item.getAttribute("aria-label") === text,
  );
  if (!found) throw new Error(`Botão "${text}" não encontrado`);
  return found;
}

function checkbox(container: HTMLElement, label: string): HTMLInputElement {
  const wrapper = Array.from(container.querySelectorAll("label.checkbox-row")).find(
    (item) => item.textContent?.trim() === label,
  );
  const input = wrapper?.querySelector<HTMLInputElement>('input[type="checkbox"]');
  if (!input) throw new Error(`Caixa "${label}" não encontrada`);
  return input;
}

function field(container: HTMLElement, label: string): HTMLInputElement {
  const wrapper = Array.from(container.querySelectorAll("label.field")).find(
    (item) => item.querySelector(".field-label")?.textContent === label,
  );
  const input = wrapper?.querySelector("input");
  if (!input) throw new Error(`Campo "${label}" não encontrado`);
  return input;
}

function setValue(element: HTMLInputElement, value: string) {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(new Event("input", { bubbles: true }));
}

function calls(name: string) {
  return rpc.mock.calls.filter(([called]) => called === name).map(([, args]) => args.input);
}

describe("etapas da assistência funeral (banco conectado)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    state.canConfigure = true;
    state.error = null;
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderPage(waitText: string) {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <AssistanceStepsPage />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain(waitText));
  }

  it("mostra as etapas e a tolerância pendentes do cliente", async () => {
    await renderPage("Etapas do atendimento");
    expect(field(container, "Etapa 1: nome").value).toBe("Receber o chamado");
    expect(field(container, "Etapa 2: nome").value).toBe("Conferir documentos");
    expect(field(container, "Dias de tolerância").value).toBe("");
    expect(container.textContent).toContain("Pendente do cliente");
  });

  it("reordena, adiciona etapa e grava pelo comando", async () => {
    await renderPage("Etapas do atendimento");
    await act(async () => button(container, "Descer etapa 1").click());
    await act(async () => button(container, "Adicionar etapa").click());
    await act(async () => setValue(field(container, "Etapa 3: nome"), "Acionar prestador"));
    await act(async () => checkbox(container, "Etapas confirmadas pelo cliente").click());
    await act(async () => button(container, "Salvar etapas").click());

    await waitFor(() => expect(calls("command_configure_assistance_steps")).toHaveLength(1));
    const input = calls("command_configure_assistance_steps")[0];
    expect(input?.organizationId).toBe(ORG);
    expect(input?.clientConfirmed).toBe(true);
    expect(input?.steps).toEqual([
      {
        code: "CONFERIR_DOCUMENTOS",
        name: "Conferir documentos",
        description: "",
        required: true,
        active: true,
      },
      {
        code: "RECEBER_CHAMADO",
        name: "Receber o chamado",
        description: "Registrar quem chamou.",
        required: true,
        active: true,
      },
      {
        code: "ACIONAR_PRESTADOR",
        name: "Acionar prestador",
        description: "",
        required: true,
        active: true,
      },
    ]);
    await waitFor(() => expect(container.textContent).toContain("Etapas salvas."));
  });

  it("não grava etapa sem nome nem texto com causa da morte", async () => {
    await renderPage("Etapas do atendimento");
    await act(async () => button(container, "Adicionar etapa").click());
    await act(async () => setValue(field(container, "Etapa 1: nome"), "Anotar causa da morte"));
    await act(async () => button(container, "Salvar etapas").click());
    const alert = container.querySelector('[role="alert"]')?.textContent ?? "";
    expect(alert).toContain("Etapa 1: Não registre a causa da morte.");
    expect(alert).toContain("Etapa 3: o nome precisa ter de 2 a 120 letras.");
    expect(calls("command_configure_assistance_steps")).toHaveLength(0);
  });

  it("grava a tolerância de atraso e recusa valor fora de 0 a 365", async () => {
    await renderPage("Tolerância de atraso");
    await act(async () => setValue(field(container, "Dias de tolerância"), "400"));
    await act(async () => button(container, "Salvar tolerância").click());
    expect(container.textContent).toContain("Use um número de 0 a 365 dias");
    expect(calls("command_update_assistance_settings")).toHaveLength(0);

    await act(async () => setValue(field(container, "Dias de tolerância"), "15"));
    await act(async () => button(container, "Salvar tolerância").click());
    await waitFor(() => expect(calls("command_update_assistance_settings")).toHaveLength(1));
    expect(calls("command_update_assistance_settings")[0]).toEqual({
      organizationId: ORG,
      clientConfirmed: false,
      overdueToleranceDays: "15",
    });
  });

  it("mostra a recusa do banco em português", async () => {
    state.error = {
      code: "42501",
      message: "Só o administrador configura as etapas da assistência funeral.",
    };
    await renderPage("Etapas do atendimento");
    await act(async () => button(container, "Salvar etapas").click());
    await waitFor(() =>
      expect(container.querySelector('[role="alert"]')?.textContent).toContain(
        "Só o administrador configura as etapas da assistência funeral.",
      ),
    );
  });

  it("quem não é administrador não vê o editor", async () => {
    state.canConfigure = false;
    await renderPage("Só o administrador configura a assistência");
    expect(container.querySelector("input")).toBe(null);
  });
});

describe("regras do formulário de etapas", () => {
  it("cria código sem acento e sem repetir", () => {
    expect(stepCodeFromName("Conferir óbito na família", new Set())).toBe(
      "CONFERIR_OBITO_NA_FAMILIA",
    );
    expect(stepCodeFromName("Receber chamado", new Set(["RECEBER_CHAMADO"]))).toBe(
      "RECEBER_CHAMADO_2",
    );
    expect(stepCodeFromName("1ª visita", new Set())).toBe("ETAPA_1_VISITA");
  });

  it("tolerância vazia fica pendente", () => {
    expect(parseTolerance("")).toEqual({ days: null });
    expect(parseTolerance("0")).toEqual({ days: 0 });
    expect(parseTolerance("-1").error).toBeDefined();
  });
});
