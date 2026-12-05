// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const auth = vi.hoisted(() => ({
  user: null as null | { id: string; email: string },
}));

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: {
      slug: "luto-cruzeiro",
      product: { commercialProductCode: "CRUZEIRO_LIFE", releaseChannel: "pilot" },
      branding: { shortName: "Teste", productName: "Gestão de Teste" },
    },
    modules: ["settings"],
    loading: false,
    hasModule: () => true,
  }),
}));

vi.mock("../src/auth/AuthProvider", () => ({
  useAuth: () => ({ user: auth.user, loading: false, session: null }),
}));

vi.mock("../src/components/BrandMark", () => ({ BrandMark: () => null }));

const { AcessosEquipePage } = await import("../src/pages/AcessosEquipePage");
const { DefinirSenhaPage } = await import("../src/pages/DefinirSenhaPage");
const { resetDemoStaffAccess, invokeStaffAccess } = await import("../src/lib/staff-access");
const { env } = await import("../src/lib/env");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

function setValue(element: HTMLInputElement | HTMLSelectElement, value: string) {
  const prototype =
    element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(
    new Event(element instanceof HTMLSelectElement ? "change" : "input", { bubbles: true }),
  );
}

async function flush() {
  for (let index = 0; index < 5; index += 1) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
  }
}

function buttonByText(container: HTMLElement, text: string) {
  return Array.from(container.querySelectorAll("button")).find((button) =>
    button.textContent?.includes(text),
  );
}

describe("telas de acesso (modo demonstração)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    resetDemoStaffAccess();
    auth.user = { id: "00000000-0000-4000-8000-000000000999", email: "demo@yatta.com.br" };
    container = document.createElement("div");
    document.body.appendChild(container);
    root = createRoot(container);
  });

  afterEach(() => {
    act(() => root.unmount());
    container.remove();
    window.history.replaceState(null, "", "/");
  });

  function render(element: React.ReactNode) {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    act(() => {
      root.render(
        <QueryClientProvider client={client}>
          <MemoryRouter>{element}</MemoryRouter>
        </QueryClientProvider>,
      );
    });
  }

  it("roda em modo demonstração nos testes", () => {
    expect(env.useMocks).toBe(true);
  });

  it("lista a equipe, convida e desliga com confirmação", async () => {
    render(<AcessosEquipePage />);
    await flush();
    expect(container.textContent).toContain("Acessos da equipe");
    expect(container.textContent).toContain("Ana Exemplo");
    expect(container.textContent).toContain("(você)");
    expect(container.textContent).not.toMatch(/ve[ií]culo|funer|telemedicina/i);

    const submit = buttonByText(container, "Enviar convite")!;
    act(() => submit.click());
    expect(container.textContent).toContain("Informe o e-mail.");
    expect(container.textContent).toContain("Escolha o papel.");

    const email = container.querySelector<HTMLInputElement>('input[type="email"]')!;
    const role = Array.from(container.querySelectorAll<HTMLSelectElement>("select")).find(
      (select) => !select.getAttribute("aria-label"),
    )!;
    act(() => {
      setValue(email, "nova.pessoa@example.com");
      setValue(role, "SELLER");
    });
    act(() => buttonByText(container, "Enviar convite")!.click());
    await flush();
    expect(container.textContent).toContain("Nenhum e-mail foi enviado");
    expect(container.textContent).toContain("nova.pessoa@example.com");

    act(() => buttonByText(container, "Desligar")!.click());
    expect(buttonByText(container, "Confirmar desligamento")).toBeTruthy();
    act(() => buttonByText(container, "Confirmar desligamento")!.click());
    await flush();
    expect(buttonByText(container, "Religar acesso")).toBeTruthy();
  });

  it('pede o e-mail em "Esqueci minha senha" e responde de forma genérica', async () => {
    auth.user = null;
    render(<DefinirSenhaPage />);
    expect(container.textContent).toContain("Esqueci minha senha");
    const email = container.querySelector<HTMLInputElement>('input[type="email"]')!;
    act(() => setValue(email, "sem-arroba"));
    const form = container.querySelector("form")!;
    act(() => {
      form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
    });
    expect(container.textContent).toContain("Informe um e-mail válido.");

    act(() => setValue(email, "alguem@example.com"));
    act(() => {
      form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
    });
    await flush();
    expect(container.textContent).toContain("Se este e-mail tiver acesso");
  });

  it("com sessão aberta pelo link pede a senha nova e valida", () => {
    window.history.replaceState(null, "", "/definir-senha#type=invite");
    render(<DefinirSenhaPage />);
    expect(container.textContent).toContain("Criar sua senha");
    const [password, confirmation] = Array.from(
      container.querySelectorAll<HTMLInputElement>('input[type="password"]'),
    );
    act(() => {
      setValue(password, "senhaBoa123");
      setValue(confirmation, "senhaBoa999");
    });
    const form = container.querySelector("form")!;
    act(() => {
      form.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
    });
    expect(container.textContent).toContain("As duas senhas não são iguais.");
  });

  it("link vencido mostra aviso e volta ao pedido de link", () => {
    window.history.replaceState(
      null,
      "",
      "/definir-senha#error=access_denied&error_code=otp_expired",
    );
    render(<DefinirSenhaPage />);
    expect(container.textContent).toContain("Este link expirou");
    expect(container.querySelector('input[type="email"]')).not.toBeNull();
  });

  it("quem já tinha conta vê o convite e só entra se aceitar", async () => {
    window.history.replaceState(null, "", "/definir-senha?modo=aceitar");
    render(<DefinirSenhaPage />);
    await flush();
    expect(container.textContent).toContain("Aceitar convite");
    expect(container.textContent).toContain("Empresa Demonstração");
    act(() => buttonByText(container, "Aceitar convite")!.click());
    await flush();

    act(() => root.unmount());
    root = createRoot(container);
    window.history.replaceState(null, "", "/definir-senha?modo=aceitar");
    render(<DefinirSenhaPage />);
    await flush();
    expect(container.textContent).toContain("Não há convite pendente");
  });

  it("link de aceite sem sessão pede para abrir o e-mail de novo", () => {
    auth.user = null;
    window.history.replaceState(null, "", "/definir-senha?modo=aceitar");
    render(<DefinirSenhaPage />);
    expect(container.textContent).toContain("abra de novo o link");
    expect(container.querySelector('input[type="password"]')).toBeNull();
  });

  it("não convida quem já está na equipe: sugere religar ou trocar papel", async () => {
    await expect(
      invokeStaffAccess("invite", "luto-cruzeiro", {
        email: "bruno.ficticio@example.com",
        roleCode: "SELLER",
      }),
    ).rejects.toThrow(/Religar acesso/);
    await expect(
      invokeStaffAccess("invite", "luto-cruzeiro", {
        email: "ana.exemplo@example.com",
        roleCode: "MANAGER",
      }),
    ).rejects.toThrow(/já faz parte/);
  });
});
