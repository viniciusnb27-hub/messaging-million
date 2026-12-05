// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { eqValue, fakeFrom, type QueryFilter } from "./supabase-query-mock";

// Frente J3: regras do plano (plan_billing_rules) com os pendentes do cliente
// em destaque. Edição só de admin.full, por command_set_plan_billing_rules.
// Valores fictícios.
const ORG = "a3000000-0000-4000-8000-0000000000a4";

const rules = {
  markers: { pending: "PENDENTE_CLIENTE", notes: ["texto de apoio"] },
  lateCharges: {
    questions: [9],
    lateFeeBasisPoints: "PENDENTE_CLIENTE",
    lateInterestMonthlyBasisPoints: 100,
    graceDays: "PENDENTE_CLIENTE",
    legalLimits: { lateFeeBasisPointsMax: 200 },
    suggestion: { lateFeeBasisPoints: 200 },
  },
  dueDate: { allowedDays: [5, 10] },
};

const state = vi.hoisted(() => ({
  permissions: ["admin.full"] as string[],
  hasRules: true,
  rpcError: null as null | { code: string; message: string },
}));

function handler(table: string, filters: QueryFilter[]) {
  if (table === "organizations") return { data: { id: ORG }, error: null };
  if (table === "organization_memberships") {
    return {
      data: [
        {
          membership_roles: [
            {
              roles: {
                role_permissions: state.permissions.map((code) => ({ permissions: { code } })),
              },
            },
          ],
        },
      ],
      error: null,
    };
  }
  if (table === "plan_billing_rules") {
    expect(eqValue(filters, "organization_id")).toBe(ORG);
    return {
      data: state.hasRules ? { rules, revision: 3, updated_at: "2026-10-18T12:00:00Z" } : null,
      error: null,
    };
  }
  return { data: null, error: { message: "tabela inesperada" } };
}

const rpc = vi.fn((_name: string, _args: { input: Record<string, unknown> }) =>
  Promise.resolve(
    state.rpcError
      ? { data: null, error: state.rpcError }
      : { data: { organizationId: ORG, revision: 4, agreementsSynced: 2 }, error: null },
  ),
);

vi.mock("../src/lib/env", () => ({
  env: {
    appName: "Cruzeiro Life",
    useMocks: false,
    apiUrl: "http://localhost:8787",
    supabaseUrl: "https://projeto.supabase.co",
    supabaseAnonKey: "local-anon-key",
  },
}));
vi.mock("../src/lib/supabase", () => ({ supabase: { from: fakeFrom(handler), rpc } }));
vi.mock("../src/auth/AuthProvider", () => ({
  useAuth: () => ({ user: { id: "a3000000-0000-4000-8000-000000000099" }, loading: false }),
}));
vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: { slug: "luto-cruzeiro", product: { commercialProductCode: "CRUZEIRO_LIFE" } },
    loading: false,
    hasModule: () => true,
  }),
}));

const { PlanRulesPage } = await import("../src/pages/PlanRulesPage");
const { flattenRules, countPending, inputToValue, planRulesError, LATE_FEE_LIMIT_MESSAGE } =
  await import("../src/lib/plan-rules");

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

function setValue(element: HTMLInputElement, value: string) {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(new Event("input", { bubbles: true }));
}

function ruleInput(container: HTMLElement, path: string): HTMLInputElement {
  const input = container.querySelector<HTMLInputElement>(`input[aria-label="${path}"]`);
  if (!input) throw new Error(`Campo ${path} não encontrado`);
  return input;
}

function saveCalls() {
  return rpc.mock.calls
    .filter(([name]) => name === "command_set_plan_billing_rules")
    .map(([, args]) => args.input);
}

describe("regras do plano (banco conectado)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    state.permissions = ["admin.full"];
    state.hasRules = true;
    state.rpcError = null;
    container = document.createElement("div");
    document.body.append(container);
    root = createRoot(container);
  });

  afterEach(async () => {
    await act(async () => root.unmount());
    container.remove();
  });

  async function renderPage(waitText = "Multa, juros e tolerância") {
    const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
    await act(async () => {
      root.render(
        <QueryClientProvider client={client}>
          <PlanRulesPage />
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain(waitText));
  }

  it("mostra o planRules atual com os pendentes do cliente em destaque", async () => {
    await renderPage();
    expect(container.textContent).toContain("Revisão 3");
    expect(container.textContent).toContain("2 campos pendentes do cliente");
    const pendingRows = container.querySelectorAll('tr[data-pending="true"]');
    expect(pendingRows).toHaveLength(2);
    expect(pendingRows[0]?.textContent).toContain("lateFeeBasisPoints");
    expect(pendingRows[0]?.textContent).toContain("Pendente do cliente");
    // Blocos de apoio (notas, perguntas, sugestão) não aparecem para edição.
    expect(container.textContent).not.toContain("texto de apoio");
    expect(container.textContent).not.toContain("suggestion");
  });

  it("filtra só os pendentes", async () => {
    await renderPage();
    const toggle = container.querySelector<HTMLInputElement>("label.checkbox-row input");
    await act(async () => toggle?.click());
    expect(container.querySelectorAll("tbody tr")).toHaveLength(2);
    expect(container.textContent).not.toContain("allowedDays");
  });

  it("sem admin.full não edita", async () => {
    state.permissions = ["finance.write"];
    await renderPage();
    expect(container.textContent).toContain("Só o administrador da empresa altera estas regras.");
    expect(
      Array.from(container.querySelectorAll("button")).some((item) =>
        item.textContent?.includes("Editar regras"),
      ),
    ).toBe(false);
  });

  it("recusa multa acima de 2% antes de enviar", async () => {
    await renderPage();
    await act(async () => button(container, "Editar regras").click());
    await act(async () => setValue(ruleInput(container, "lateCharges.lateFeeBasisPoints"), "300"));
    await act(async () => button(container, "Salvar regras").click());
    expect(container.querySelector('[role="alert"]')?.textContent).toContain(
      LATE_FEE_LIMIT_MESSAGE,
    );
    expect(saveCalls()).toHaveLength(0);
  });

  it("grava as regras pelo comando, mantendo os blocos de apoio", async () => {
    await renderPage();
    await act(async () => button(container, "Editar regras").click());
    await act(async () => setValue(ruleInput(container, "lateCharges.lateFeeBasisPoints"), "200"));
    await act(async () => setValue(ruleInput(container, "lateCharges.graceDays"), "3"));
    const apply = Array.from(container.querySelectorAll("label.checkbox-row")).find((item) =>
      item.textContent?.startsWith("Aplicar multa"),
    );
    await act(async () => apply?.querySelector("input")?.click());
    await act(async () => button(container, "Salvar regras").click());

    await waitFor(() => expect(saveCalls()).toHaveLength(1));
    const input = saveCalls()[0];
    expect(input?.organizationId).toBe(ORG);
    expect(input?.applyLateTermsToPendingAgreements).toBe(true);
    expect(input?.rules).toEqual({
      ...rules,
      lateCharges: { ...rules.lateCharges, lateFeeBasisPoints: 200, graceDays: 3 },
    });
    await waitFor(() =>
      expect(container.textContent).toContain(
        "Regras salvas (revisão 4). 2 contrato(s) atualizados.",
      ),
    );
  });

  it("mostra em português a recusa do banco para multa acima de 2%", async () => {
    state.rpcError = {
      code: "22023",
      message: "multa acima de 2% não é permitida (CDC art. 52).",
    };
    await renderPage();
    await act(async () => button(container, "Editar regras").click());
    await act(async () => button(container, "Salvar regras").click());
    await waitFor(() =>
      expect(container.querySelector('[role="alert"]')?.textContent).toContain(
        LATE_FEE_LIMIT_MESSAGE,
      ),
    );
  });

  it("sem regras gravadas avisa que tudo vale como pendente", async () => {
    state.hasRules = false;
    await renderPage("Regras ainda não gravadas");
  });
});

describe("leitura do planRules", () => {
  it("lista as folhas e conta os pendentes", () => {
    expect(flattenRules(rules).map((field) => field.path.join("."))).toEqual([
      "lateCharges.lateFeeBasisPoints",
      "lateCharges.lateInterestMonthlyBasisPoints",
      "lateCharges.graceDays",
      "lateCharges.legalLimits.lateFeeBasisPointsMax",
      "dueDate.allowedDays",
    ]);
    expect(countPending(rules)).toBe(2);
  });

  it("converte o texto digitado", () => {
    expect(inputToValue("200")).toBe(200);
    expect(inputToValue("[5, 10]")).toEqual([5, 10]);
    expect(inputToValue("true")).toBe(true);
    expect(inputToValue("ADHESION_TOTAL")).toBe("ADHESION_TOTAL");
    expect(inputToValue("PENDENTE_CLIENTE")).toBe("PENDENTE_CLIENTE");
  });

  it("traduz a permissão negada", () => {
    expect(planRulesError({ code: "42501", message: "permissão negada." }).message).toBe(
      "Só o administrador da empresa altera as regras do plano.",
    );
  });
});
