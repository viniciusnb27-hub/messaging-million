// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// A demonstração (VITE_USE_MOCKS=true, padrão) continua igual: estado local,
// nenhuma chamada ao banco.
const rpc = vi.fn();
const from = vi.fn();

vi.mock("../src/lib/supabase", () => ({ supabase: { from, rpc } }));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro" },
    modules: ["sales", "sellers"],
    loading: false,
    hasModule: () => true,
  }),
}));

const { env } = await import("../src/lib/env");
const { TeamPage } = await import("../src/pages/TeamPage");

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

function typeInto(input: HTMLInputElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set;
  setter?.call(input, value);
  input.dispatchEvent(new Event("input", { bubbles: true }));
}

function chooseOption(select: HTMLSelectElement, value: string) {
  // eslint-disable-next-line @typescript-eslint/unbound-method
  const setter = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, "value")?.set;
  setter?.call(select, value);
  select.dispatchEvent(new Event("change", { bubbles: true }));
}

function buttonByText(container: HTMLElement, text: string): HTMLButtonElement {
  const button = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!button) throw new Error(`Botão "${text}" não encontrado`);
  return button;
}

function fieldByLabel<T extends HTMLElement>(container: HTMLElement, label: string): T {
  const field = Array.from(container.querySelectorAll("label.field")).find(
    (item) => item.querySelector(".field-label")?.textContent === label,
  );
  const control = field?.querySelector("input, select");
  if (!control) throw new Error(`Campo "${label}" não encontrado`);
  return control as T;
}

describe("TeamPage demo mode", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  it("keeps the local demo flow without touching the database", async () => {
    expect(env.useMocks).toBe(true);
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <TeamPage />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain("Vendedor Demo 01"));
    expect(container.textContent).toContain("Demonstração segura");
    expect(container.textContent).toContain(
      "Cadastros, atribuições e suspensões ficam somente nesta sessão e usam dados fictícios.",
    );
    expect(container.textContent).toContain("Acessos ativos");
    expect(container.textContent).toContain("Primeiro acesso");

    await act(async () => buttonByText(container, "Novo vendedor").click());
    expect(container.textContent).toContain(
      "No modo demo, o cadastro fica somente nesta sessão do navegador.",
    );
    expect(container.textContent).not.toContain("Código de indicação (opcional)");
    const save = buttonByText(container, "Salvar vendedor");
    expect(save.disabled).toBe(false);

    await act(async () => save.click());
    expect(container.textContent).toContain("Revise os campos destacados antes de salvar.");

    await act(async () => typeInto(fieldByLabel(container, "Nome completo"), "Maria Exemplo"));
    await act(async () =>
      typeInto(fieldByLabel(container, "E-mail de trabalho"), "maria@exemplo.test"),
    );
    await act(async () =>
      chooseOption(fieldByLabel<HTMLSelectElement>(container, "Equipe"), "Equipe Principal"),
    );
    await act(async () =>
      chooseOption(fieldByLabel<HTMLSelectElement>(container, "Supervisor"), "3"),
    );
    await act(async () => buttonByText(container, "Salvar vendedor").click());

    await waitFor(() =>
      expect(container.textContent).toContain(
        "Vendedor criado somente nesta demonstração local. Nenhuma credencial temporária foi exibida ou armazenada.",
      ),
    );
    expect(container.textContent).toContain("Perfil · Maria Exemplo");
    expect(buttonByText(container, "Suspender acesso").disabled).toBe(false);
    await act(async () => buttonByText(container, "Suspender acesso").click());
    expect(buttonByText(container, "Reativar acesso")).toBeTruthy();
    expect(rpc).not.toHaveBeenCalled();
    expect(from).not.toHaveBeenCalled();
  });
});
