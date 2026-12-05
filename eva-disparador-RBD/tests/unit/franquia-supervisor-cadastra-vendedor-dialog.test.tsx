// @vitest-environment jsdom
// F50-U: no modal "Adicionar à equipe" a supervisora também cadastra um vendedor novo
// (nome, e-mail, celular e contrato) pela edge admin-create-user. Sem senha na tela; o papel
// não é escolhido (é sempre vendedor); a flag esconde a opção; resposta neutra aparece como erro.
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const m = vi.hoisted(() => ({
  rpc: vi.fn(),
  invoke: vi.fn(),
  flags: {} as Record<string, boolean>,
}));

vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    rpc: (...a: unknown[]) => m.rpc(...a),
    functions: { invoke: (...a: unknown[]) => m.invoke(...a) },
  },
}));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    isError: false,
    data: { empresaId: "emp-1", roles: ["seller"], capabilities: [], featureFlags: m.flags },
  }),
}));
// Select nativo no lugar do Radix (jsdom não abre o popover).
vi.mock("@/components/ui/select", () => ({
  Select: ({
    value,
    onValueChange,
    children,
  }: {
    value: string;
    onValueChange: (v: string) => void;
    children: ReactNode;
  }) => (
    <select
      aria-label="select"
      value={value}
      onChange={(event) => onValueChange(event.target.value)}
    >
      <option value="">—</option>
      {children}
    </select>
  ),
  SelectTrigger: () => null,
  SelectValue: () => null,
  SelectContent: ({ children }: { children: ReactNode }) => <>{children}</>,
  SelectItem: ({ value, children }: { value: string; children: ReactNode }) => (
    <option value={value}>{children}</option>
  ),
}));

import { RevendaAddSellerDialog } from "@/components/eva/RevendaAddSellerDialog";

function abrir(actor: "owner" | "leader" = "leader") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <RevendaAddSellerDialog
        empresaId="emp-1"
        businessUnitId="bu-1"
        revendaName="Franquia Juliana"
        actor={actor}
      />
    </QueryClientProvider>,
  );
  fireEvent.click(screen.getByRole("button", { name: "Adicionar à equipe" }));
}

function preencher() {
  fireEvent.click(screen.getByRole("button", { name: "Cadastrar vendedor novo" }));
  fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Maria Vendedora" } });
  fireEvent.change(screen.getByLabelText("E-mail"), { target: { value: "maria@example.test" } });
  fireEvent.change(screen.getByLabelText("Celular (WhatsApp)"), {
    target: { value: "(11) 91234-5678" },
  });
  fireEvent.change(screen.getByRole("combobox", { name: "select" }), {
    target: { value: "MEI" },
  });
}

describe("modal Adicionar à equipe: cadastrar vendedor novo (F50-U)", () => {
  afterEach(cleanup);
  beforeEach(() => {
    m.rpc.mockReset();
    m.invoke.mockReset();
    m.flags = { "eva.franquia_supervisor_cadastra_vendedor": true };
    m.rpc.mockResolvedValue({ data: { candidates: [] }, error: null });
  });

  it("com a flag desligada a opção não aparece e fica a mensagem antiga", async () => {
    m.flags = {};
    abrir();
    expect(await screen.findByText(/Cadastre antes o usuário com o papel Vendedor/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Cadastrar vendedor novo" })).toBeNull();
  });

  it("a Diretoria (owner) não vê a opção: ela cadastra em Usuários", async () => {
    abrir("owner");
    expect(await screen.findByText(/Cadastre antes o usuário/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Cadastrar vendedor novo" })).toBeNull();
  });

  it("envia nome, e-mail, celular e contrato pela edge, sem senha nem papel", async () => {
    m.invoke.mockResolvedValue({
      data: {
        status: "submitted",
        message:
          "Pedido registrado. Se este e-mail puder entrar na equipe, a pessoa recebe no e-mail o convite de primeiro acesso e cria a própria senha.",
      },
      error: null,
    });
    abrir();
    expect(await screen.findByText(/Use "Cadastrar vendedor novo"/)).toBeTruthy();
    preencher();
    expect(document.querySelector('input[type="password"]')).toBeNull();
    expect(screen.queryByLabelText(/Papel/)).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Cadastrar e enviar convite" }));
    await waitFor(() => expect(m.invoke).toHaveBeenCalledTimes(1));
    const [name, options] = m.invoke.mock.calls[0] as [string, { body: Record<string, unknown> }];
    expect(name).toBe("admin-create-user");
    expect(options.body).toEqual({
      action: "franchise-invite-seller",
      empresaId: "emp-1",
      businessUnitId: "bu-1",
      name: "Maria Vendedora",
      email: "maria@example.test",
      phone: "(11) 91234-5678",
      contractType: "MEI",
    });
    expect(options.body).not.toHaveProperty("password");
    expect(options.body).not.toHaveProperty("role");
    expect(
      await screen.findByText(/convite de primeiro acesso e cria a própria senha/),
    ).toBeTruthy();
  });

  it("resposta neutra (e-mail de fora) aparece sem dados de ninguém", async () => {
    m.invoke.mockResolvedValue({
      data: { status: "neutral", message: "Não foi possível cadastrar este e-mail aqui." },
      error: null,
    });
    abrir();
    await screen.findByText(/Use "Cadastrar vendedor novo"/);
    preencher();
    fireEvent.click(screen.getByRole("button", { name: "Cadastrar e enviar convite" }));
    expect((await screen.findByRole("alert")).textContent).toBe(
      "Não foi possível cadastrar este e-mail aqui.",
    );
  });

  it("valida o celular antes de chamar o servidor", async () => {
    abrir();
    await screen.findByText(/Use "Cadastrar vendedor novo"/);
    preencher();
    fireEvent.change(screen.getByLabelText("Celular (WhatsApp)"), { target: { value: "123" } });
    fireEvent.click(screen.getByRole("button", { name: "Cadastrar e enviar convite" }));
    expect((await screen.findByRole("alert")).textContent).toContain("celular");
    expect(m.invoke).not.toHaveBeenCalled();
  });

  it("recusa do servidor (flag desligada no banco) mostra a frase do servidor", async () => {
    m.invoke.mockResolvedValue({
      data: null,
      error: {
        message: "Edge Function returned a non-2xx status code",
        context: new Response(
          JSON.stringify({
            error: "O cadastro de vendedor pela supervisora ainda está desligado.",
          }),
          { status: 403 },
        ),
      },
    });
    abrir();
    await screen.findByText(/Use "Cadastrar vendedor novo"/);
    preencher();
    fireEvent.click(screen.getByRole("button", { name: "Cadastrar e enviar convite" }));
    expect((await screen.findByRole("alert")).textContent).toContain("ainda está desligado");
  });
});
