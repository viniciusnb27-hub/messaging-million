// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { eqValue, fakeFrom, type QueryFilter } from "./supabase-query-mock";

// Frente J3: lotes da carteira importada (Importações > painel da Luto), com o
// banco conectado. Liberar a cobrança e desfazer o lote (confirmação dupla)
// vão pela Edge Function luto-import. Dados fictícios.
const ORG = "a3000000-0000-4000-8000-0000000000a2";
const JOB_COMMITTED = "a3000000-0000-4000-8000-0000000000b1";
const JOB_ROLLED_BACK = "a3000000-0000-4000-8000-0000000000b2";

const state = vi.hoisted(() => ({
  profile: "cruzeiro",
  canManage: true,
}));

const tables: string[] = [];

function handler(table: string, filters: QueryFilter[]) {
  tables.push(table);
  if (table === "organizations") return { data: { id: ORG }, error: null };
  if (table === "luto_portfolio_imports") {
    expect(eqValue(filters, "organization_id")).toBe(ORG);
    return {
      data: [
        {
          import_job_id: JOB_COMMITTED,
          status: "COMMITTED",
          families: 12,
          contracts: 14,
          conflicts: 0,
          summary: { openInstallments: 5, openInstallmentsReleased: 0 },
          created_at: "2026-10-18T12:00:00Z",
          committed_at: "2026-10-18T13:00:00Z",
          rolled_back_at: null,
          rollback_reason: null,
        },
        {
          import_job_id: JOB_ROLLED_BACK,
          status: "ROLLED_BACK",
          families: 3,
          contracts: 3,
          conflicts: 0,
          summary: {},
          created_at: "2026-10-17T12:00:00Z",
          committed_at: "2026-10-17T13:00:00Z",
          rolled_back_at: "2026-10-17T15:00:00Z",
          rollback_reason: "Planilha errada",
        },
      ],
      error: null,
    };
  }
  return { data: [], error: null };
}

const invoke = vi.fn((_name: string, options: { body: Record<string, unknown> }) =>
  Promise.resolve({
    data: {
      ok: true,
      result:
        options.body.action === "release"
          ? { importJobId: options.body.importJobId, openInstallmentsReleased: 5 }
          : { importJobId: options.body.importJobId, status: "ROLLED_BACK" },
    },
    error: null,
  }),
);
const rpc = vi.fn(() => Promise.resolve({ data: state.canManage, error: null }));

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));
vi.mock("../src/lib/supabase", () => ({
  supabase: { from: fakeFrom(handler), rpc, functions: { invoke } },
}));
vi.mock("../src/auth/AuthProvider", () => ({
  useAuth: () => ({ user: { id: "a3000000-0000-4000-8000-000000000099" }, loading: false }),
}));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () =>
    state.profile === "cruzeiro"
      ? {
          tenant: { slug: "luto-cruzeiro", product: { commercialProductCode: "CRUZEIRO_LIFE" } },
          loading: false,
          hasModule: (module: string) =>
            ["funeral_assistance", "telemedicine", "imports"].includes(module),
        }
      : {
          tenant: {
            slug: "celomar-patrimonio",
            product: { commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS" },
          },
          loading: false,
          hasModule: (module: string) =>
            ["vehicle_sales", "vehicle_rentals", "imports", "assets"].includes(module),
        },
}));

const { ImportCenterPage } = await import("../src/pages/ImportCenterPage");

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
  const found = Array.from(container.querySelectorAll("button")).find((item) =>
    item.textContent?.includes(text),
  );
  if (!found) throw new Error(`Botão "${text}" não encontrado`);
  return found;
}

function hasButton(container: HTMLElement, text: string): boolean {
  return Array.from(container.querySelectorAll("button")).some((item) =>
    item.textContent?.includes(text),
  );
}

function setValue(element: HTMLInputElement, value: string) {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(new Event("input", { bubbles: true }));
}

function bodies(action: string) {
  return invoke.mock.calls
    .map(([, options]) => options.body)
    .filter((body) => body.action === action);
}

describe("lotes da carteira importada (banco conectado)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    tables.length = 0;
    state.profile = "cruzeiro";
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
          <ImportCenterPage />
        </QueryClientProvider>,
      );
    });
  }

  it("lista os lotes com situação e mensalidades liberadas", async () => {
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("Lotes importados da carteira"));
    await waitFor(() => expect(container.textContent).toContain("Gravado"));
    expect(container.textContent).toContain("Desfeito");
    expect(container.textContent).toContain("0 de 5 em aberto");
    await waitFor(() => expect(hasButton(container, "Desfazer lote")).toBe(true));
    // Lote já desfeito não tem ação.
    expect(
      Array.from(container.querySelectorAll("button")).filter((item) =>
        item.textContent?.includes("Desfazer lote"),
      ),
    ).toHaveLength(1);
  });

  it("libera a cobrança das mensalidades em aberto depois de confirmar", async () => {
    await renderPage();
    await waitFor(() =>
      expect(hasButton(container, "Liberar cobrança das mensalidades em aberto")).toBe(true),
    );
    await act(async () => button(container, "Liberar cobrança das mensalidades em aberto").click());
    expect(bodies("release")).toHaveLength(0);
    await act(async () => button(container, "Confirmar liberação").click());
    await waitFor(() => expect(bodies("release")).toHaveLength(1));
    expect(bodies("release")[0]).toEqual({
      tenantSlug: "luto-cruzeiro",
      action: "release",
      importJobId: JOB_COMMITTED,
      openInstallments: true,
      futureBilling: false,
    });
    await waitFor(() =>
      expect(container.textContent).toContain(
        "Cobrança liberada: 5 mensalidade(s) em aberto podem ser cobradas.",
      ),
    );
  });

  it("desfaz o lote só depois da confirmação dupla com motivo", async () => {
    await renderPage();
    await waitFor(() => expect(hasButton(container, "Desfazer lote")).toBe(true));
    await act(async () => button(container, "Desfazer lote").click());

    // 1ª confirmação: motivo obrigatório.
    expect(button(container, "Continuar").disabled).toBe(true);
    const reason = container.querySelector<HTMLInputElement>(
      'section[aria-label="Desfazer lote: motivo"] input',
    );
    if (!reason) throw new Error("Campo do motivo não encontrado");
    await act(async () => setValue(reason, "Planilha com erro"));
    await act(async () => button(container, "Continuar").click());
    expect(bodies("rollback")).toHaveLength(0);

    // 2ª confirmação: final.
    expect(container.textContent).toContain("Tem certeza? Esta é a confirmação final.");
    await act(async () => button(container, "Sim, desfazer o lote").click());
    await waitFor(() => expect(bodies("rollback")).toHaveLength(1));
    expect(bodies("rollback")[0]).toEqual({
      tenantSlug: "luto-cruzeiro",
      action: "rollback",
      importJobId: JOB_COMMITTED,
      reason: "Planilha com erro",
    });
  });

  it("voltar na confirmação final não desfaz nada", async () => {
    await renderPage();
    await waitFor(() => expect(hasButton(container, "Desfazer lote")).toBe(true));
    await act(async () => button(container, "Desfazer lote").click());
    const reason = container.querySelector<HTMLInputElement>(
      'section[aria-label="Desfazer lote: motivo"] input',
    );
    if (!reason) throw new Error("Campo do motivo não encontrado");
    await act(async () => setValue(reason, "Planilha com erro"));
    await act(async () => button(container, "Continuar").click());
    await act(async () => button(container, "Não desfazer").click());
    expect(container.textContent).not.toContain("confirmação final");
    expect(bodies("rollback")).toHaveLength(0);
  });

  it("quem não é administrador vê os lotes sem os botões", async () => {
    state.canManage = false;
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("Gravado"));
    await waitFor(() =>
      expect(container.textContent).toContain(
        "Só o administrador libera a cobrança ou desfaz um lote.",
      ),
    );
    expect(hasButton(container, "Desfazer lote")).toBe(false);
    expect(hasButton(container, "Liberar cobrança")).toBe(false);
  });

  it("Celomar não vê os lotes da carteira do plano", async () => {
    state.profile = "celomar";
    await renderPage();
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 60));
    });
    expect(container.textContent).not.toContain("Lotes importados da carteira");
    expect(container.textContent).not.toMatch(/mensalidade/i);
    expect(tables).not.toContain("luto_portfolio_imports");
  });
});
