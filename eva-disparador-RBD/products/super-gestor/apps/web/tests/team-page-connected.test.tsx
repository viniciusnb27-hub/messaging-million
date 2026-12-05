// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

// Tela Equipe comercial com o banco conectado (VITE_USE_MOCKS=false).
// Dados fictícios.
const ORG = "a6100000-0000-4000-8000-00000000000a";
const SUPERVISOR_ID = "a6600000-0000-4000-8000-000000000001";
const SELLER_ID = "a6600000-0000-4000-8000-000000000002";

const teamRows = [
  {
    id: SUPERVISOR_ID,
    organization_id: ORG,
    full_name: "Supervisora Exemplo",
    referral_code: "VEND001",
    status: "ACTIVE",
    team_name: "Equipe Centro",
    sales_this_month: 0,
    team_id: "team-1",
    team_role: "SUPERVISOR",
    supervisor_seller_id: null,
    supervisor_name: null,
    access_linked: true,
    access_status: "ACTIVE",
    portfolio_count: 0,
  },
  {
    id: SELLER_ID,
    organization_id: ORG,
    full_name: "Vendedor Exemplo",
    referral_code: "VEND002",
    status: "ACTIVE",
    team_name: "Equipe Centro",
    sales_this_month: 4,
    team_id: "team-1",
    team_role: "SELLER",
    supervisor_seller_id: SUPERVISOR_ID,
    supervisor_name: "Supervisora Exemplo",
    access_linked: false,
    access_status: "NONE",
    portfolio_count: 2,
  },
];

const state = { canManage: true };
const rpc = vi.fn((name: string, args: { input: Record<string, unknown> }) => {
  if (name === "sales_team_context") {
    return Promise.resolve({
      data: {
        organizationId: ORG,
        canManage: state.canManage,
        currentSellerId: null,
        teams: [{ id: "team-1", name: "Equipe Centro" }],
      },
      error: null,
    });
  }
  if (name === "command_create_seller") {
    return Promise.resolve({
      data: { sellerId: "new-seller", referralCode: "VEND003", accessStatus: "NONE" },
      error: null,
    });
  }
  if (name === "command_transfer_seller_portfolio") {
    return Promise.resolve({ data: { transferredCount: 2, ...args.input }, error: null });
  }
  return Promise.resolve({ data: { sellerId: args.input.sellerId, changed: true }, error: null });
});
const order = vi.fn(() => Promise.resolve({ data: teamRows, error: null }));
const from = vi.fn(() => ({ select: () => ({ order }) }));

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));
vi.mock("../src/lib/supabase", () => ({ supabase: { from, rpc } }));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro" },
    modules: ["sales", "sellers"],
    loading: false,
    hasModule: () => true,
  }),
}));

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
  const field = Array.from(container.querySelectorAll("label.field")).find((item) =>
    item.querySelector(".field-label")?.textContent?.startsWith(label),
  );
  const control = field?.querySelector("input, select");
  if (!control) throw new Error(`Campo "${label}" não encontrado`);
  return control as T;
}

function rpcCalls(name: string) {
  return rpc.mock.calls.filter(([called]) => called === name).map(([, args]) => args.input);
}

describe("TeamPage connected to the database", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    state.canManage = true;
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderPage() {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <TeamPage />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain("Vendedor Exemplo"));
    await waitFor(() => expect(rpcCalls("sales_team_context")).toHaveLength(1));
  }

  async function openProfile(name: string) {
    const row = Array.from(container.querySelectorAll("tbody tr")).find((item) =>
      item.textContent?.includes(name),
    ) as HTMLElement;
    await act(async () => buttonByText(row, "Ver perfil").click());
    await waitFor(() => expect(container.textContent).toContain(`Perfil · ${name}`));
  }

  it("lists sellers from the database with the right status and access", async () => {
    await renderPage();
    expect(from).toHaveBeenCalledWith("v_team_summary");
    await waitFor(() =>
      expect(container.textContent).toContain(
        "Cadastros, supervisores, suspensões e transferências de carteira ficam gravados",
      ),
    );
    expect(container.textContent).toContain("Equipe conectada ao banco");
    expect(container.textContent).toContain("Sem conta de acesso");
    expect(container.textContent).toContain("4 vendas no mês · 2 clientes");
    expect(container.textContent).not.toContain("Operação conectada pendente");
  });

  it("creates a seller with only the name filled", async () => {
    await renderPage();
    await waitFor(() => expect(buttonByText(container, "Novo vendedor").disabled).toBe(false));
    await act(async () => buttonByText(container, "Novo vendedor").click());

    const save = buttonByText(container, "Salvar vendedor");
    expect(save.disabled).toBe(false);
    await act(async () => typeInto(fieldByLabel(container, "Nome completo"), "Vendedora Nova"));
    await act(async () => save.click());

    await waitFor(() => expect(rpcCalls("command_create_seller")).toHaveLength(1));
    const [input] = rpcCalls("command_create_seller");
    expect(input).toMatchObject({
      organizationId: ORG,
      fullName: "Vendedora Nova",
      teamRole: "SELLER",
    });
    expect(typeof input?.idempotencyKey).toBe("string");
    expect(input).not.toHaveProperty("accessEmail");
    await waitFor(() =>
      expect(container.textContent).toContain("Vendedor cadastrado com o código VEND003"),
    );
  });

  it("suspends, changes supervisor and transfers the portfolio from the profile", async () => {
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("ficam gravados"));
    await openProfile("Vendedor Exemplo");

    await act(async () => buttonByText(container, "Suspender vendedor").click());
    await waitFor(() =>
      expect(rpcCalls("command_set_seller_status")).toEqual([
        { sellerId: SELLER_ID, status: "SUSPENDED" },
      ]),
    );
    await waitFor(() => expect(container.textContent).toContain("Vendedor suspenso."));

    await act(async () =>
      chooseOption(fieldByLabel<HTMLSelectElement>(container, "Supervisor responsável"), ""),
    );
    await waitFor(() =>
      expect(rpcCalls("command_assign_seller_supervisor")).toEqual([
        { sellerId: SELLER_ID, supervisorSellerId: null },
      ]),
    );

    await waitFor(() =>
      expect(fieldByLabel<HTMLSelectElement>(container, "Transferir carteira para").disabled).toBe(
        false,
      ),
    );
    await act(async () =>
      chooseOption(
        fieldByLabel<HTMLSelectElement>(container, "Transferir carteira para"),
        SUPERVISOR_ID,
      ),
    );
    await act(async () => buttonByText(container, "Transferir carteira").click());
    expect(rpcCalls("command_transfer_seller_portfolio")).toHaveLength(0);
    await act(async () =>
      buttonByText(container, "Confirmar: 2 clientes para Supervisora Exemplo").click(),
    );
    await waitFor(() =>
      expect(rpcCalls("command_transfer_seller_portfolio")).toEqual([
        { fromSellerId: SELLER_ID, toSellerId: SUPERVISOR_ID },
      ]),
    );
    await waitFor(() =>
      expect(container.textContent).toContain("2 clientes transferidos para Supervisora Exemplo."),
    );
  });

  it("keeps a seller without permission in read-only mode", async () => {
    state.canManage = false;
    await renderPage();
    await waitFor(() =>
      expect(container.textContent).toContain(
        "Você pode consultar a equipe. Só o administrador ou o gestor comercial faz alterações.",
      ),
    );
    expect(buttonByText(container, "Novo vendedor").disabled).toBe(true);
    await openProfile("Vendedor Exemplo");
    expect(buttonByText(container, "Suspender vendedor").disabled).toBe(true);
    expect(buttonByText(container, "Salvar alterações").disabled).toBe(true);
    expect(fieldByLabel<HTMLSelectElement>(container, "Supervisor responsável").disabled).toBe(
      true,
    );
    expect(
      rpc.mock.calls.filter(([name]) => name !== "sales_team_context").map(([name]) => name),
    ).toEqual([]);
  });
});
