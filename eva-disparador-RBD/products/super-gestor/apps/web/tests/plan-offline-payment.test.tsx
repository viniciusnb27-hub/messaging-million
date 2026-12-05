// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { eqValue, fakeFrom, type QueryFilter } from "./supabase-query-mock";

// Frente J3: mensalidades do plano na visão 360 e baixa manual no balcão, com
// o banco conectado (VITE_USE_MOCKS=false). Dados fictícios.
const ORG = "a3000000-0000-4000-8000-0000000000a1";
const ACCOUNT = "a3000000-0000-4000-8000-0000000000c1";
const HOUSEHOLD = "a3000000-0000-4000-8000-0000000000d1";
const AGREEMENT = "a3000000-0000-4000-8000-0000000000e1";
const OVERDUE = "a3000000-0000-4000-8000-0000000000f1";
const PAID = "a3000000-0000-4000-8000-0000000000f2";

const state = vi.hoisted(() => ({
  profile: "cruzeiro",
  permissions: ["finance.read", "finance.write"] as string[],
  rpcError: null as null | { code: string; message: string },
}));

const tables: string[] = [];

function handler(table: string, filters: QueryFilter[]) {
  tables.push(table);
  if (table === "organizations") return { data: { id: ORG }, error: null };
  if (table === "organization_memberships") {
    return {
      data: [
        {
          id: "m1",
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
  if (table === "app_customer_360_directory") {
    return {
      data: {
        id: eqValue(filters, "id"),
        display_name: "Família Exemplo",
        account_kind: "HOUSEHOLD",
        identifier_last4: "0101",
        primary_contact_masked: "(11) 9****-0000",
        financial_status: "OVERDUE",
        risk_level: "LOW",
      },
      error: null,
    };
  }
  if (table === "customer_accounts") {
    return { data: { organization_id: ORG, household_id: HOUSEHOLD }, error: null };
  }
  if (table === "billing_agreements") {
    return { data: [{ id: AGREEMENT, number: "ACD-000001" }], error: null };
  }
  if (table === "receivable_obligations") {
    return {
      data: [
        {
          id: PAID,
          billing_agreement_id: AGREEMENT,
          sequence: 1,
          description: "Mensalidade 09/2026",
          due_date: "2026-09-10",
          original_amount_cents: 8990,
          paid_amount_cents: 8990,
          waived_amount_cents: 0,
          correction_cents: 0,
          status: "PAID",
        },
        {
          id: OVERDUE,
          billing_agreement_id: AGREEMENT,
          sequence: 2,
          description: "Mensalidade 10/2026",
          due_date: "2026-10-10",
          original_amount_cents: 8990,
          paid_amount_cents: 0,
          waived_amount_cents: 0,
          correction_cents: 0,
          status: "OVERDUE",
        },
      ],
      error: null,
    };
  }
  return { data: null, error: { message: `tabela inesperada ${table}` } };
}

const rpc = vi.fn((name: string, _args: { input: Record<string, unknown> }) =>
  Promise.resolve(
    name === "command_record_plan_offline_payment" && state.rpcError
      ? { data: null, error: state.rpcError }
      : { data: { offlinePaymentId: "x1", status: "PAID" }, error: null },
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
  useTenantRuntime: () =>
    state.profile === "cruzeiro"
      ? {
          tenant: { slug: "luto-cruzeiro", product: { commercialProductCode: "CRUZEIRO_LIFE" } },
          loading: false,
          hasModule: (module: string) =>
            ["funeral_assistance", "telemedicine", "billing"].includes(module),
        }
      : {
          tenant: {
            slug: "celomar-patrimonio",
            product: { commercialProductCode: "YATTA_PATRIMONIO_RECEBIVEIS" },
          },
          loading: false,
          hasModule: (module: string) =>
            ["vehicle_sales", "vehicle_rentals", "billing", "assets"].includes(module),
        },
}));

const { Customer360Page } = await import("../src/pages/Customer360Page");
const { offlinePaymentError, validateOfflinePayment, paidAtFor } =
  await import("../src/lib/plan-installments");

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

function setValue(element: HTMLInputElement | HTMLSelectElement, value: string) {
  const prototype =
    element instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(
    new Event(element instanceof HTMLSelectElement ? "change" : "input", { bubbles: true }),
  );
}

function buttons(container: HTMLElement, text: string) {
  return Array.from(container.querySelectorAll("button")).filter((button) =>
    button.textContent?.includes(text),
  );
}

function field<T extends HTMLElement>(container: HTMLElement, label: string): T {
  const wrapper = Array.from(container.querySelectorAll("label.field")).find((item) =>
    item.querySelector(".field-label")?.textContent?.startsWith(label),
  );
  const control = wrapper?.querySelector("input, select");
  if (!control) throw new Error(`Campo "${label}" não encontrado`);
  return control as T;
}

function offlineCalls() {
  return rpc.mock.calls
    .filter(([name]) => name === "command_record_plan_offline_payment")
    .map(([, args]) => args.input);
}

describe("baixa manual no balcão (visão 360, banco conectado)", () => {
  let container: HTMLDivElement;
  let root: Root;

  beforeEach(() => {
    vi.clearAllMocks();
    tables.length = 0;
    state.profile = "cruzeiro";
    state.permissions = ["finance.read", "finance.write"];
    state.rpcError = null;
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
          <MemoryRouter initialEntries={[`/clientes/${ACCOUNT}`]}>
            <Routes>
              <Route path="/clientes/:id" element={<Customer360Page />} />
            </Routes>
          </MemoryRouter>
        </QueryClientProvider>,
      );
    });
    await waitFor(() => expect(container.textContent).toContain("Família Exemplo"));
  }

  it("mostra as mensalidades e o botão só na que está em aberto", async () => {
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("Mensalidade 10/2026"));
    expect(container.textContent).toContain("Mensalidades do plano");
    expect(container.textContent).toContain("Vencida");
    expect(container.textContent).toContain("R$ 89,90");
    await waitFor(() =>
      expect(buttons(container, "Registrar pagamento no balcão")).toHaveLength(1),
    );
  });

  it("registra o pagamento com forma, canal, cobrador e recibo", async () => {
    await renderPage();
    await waitFor(() =>
      expect(buttons(container, "Registrar pagamento no balcão")).toHaveLength(1),
    );
    await act(async () => buttons(container, "Registrar pagamento no balcão")[0]?.click());
    expect(container.querySelector('form[aria-label="Registrar pagamento no balcão"]')).not.toBe(
      null,
    );

    await act(async () => {
      setValue(field<HTMLSelectElement>(container, "Forma de pagamento"), "CASH");
      setValue(field<HTMLSelectElement>(container, "Canal"), "COLLECTOR");
      setValue(field<HTMLInputElement>(container, "Cobrador"), "Cobrador Exemplo");
      setValue(field<HTMLInputElement>(container, "Número do recibo"), "REC-0042");
    });
    await act(async () => buttons(container, "Confirmar pagamento")[0]?.click());

    await waitFor(() => expect(offlineCalls()).toHaveLength(1));
    const input = offlineCalls()[0];
    expect(input).toMatchObject({
      organizationId: ORG,
      receivableObligationId: OVERDUE,
      amountCents: 8990,
      paymentMethod: "CASH",
      channel: "COLLECTOR",
      collectedBy: "Cobrador Exemplo",
      receiptNumber: "REC-0042",
    });
    expect(String(input?.idempotencyKey)).toMatch(/^balcao-/);
    await waitFor(() =>
      expect(container.textContent).toContain("Pagamento de R$ 89,90 registrado na mensalidade."),
    );
  });

  it("confere o formulário antes de chamar o banco", async () => {
    await renderPage();
    await waitFor(() =>
      expect(buttons(container, "Registrar pagamento no balcão")).toHaveLength(1),
    );
    await act(async () => buttons(container, "Registrar pagamento no balcão")[0]?.click());
    await act(async () => {
      setValue(field<HTMLSelectElement>(container, "Canal"), "COLLECTOR");
    });
    await act(async () => buttons(container, "Confirmar pagamento")[0]?.click());
    expect(container.textContent).toContain("Escolha a forma de pagamento.");
    expect(container.textContent).toContain("Informe o nome do cobrador.");
    expect(offlineCalls()).toHaveLength(0);
  });

  it("mostra em português o erro do banco quando o valor passa do devido", async () => {
    state.rpcError = { code: "22023", message: "valor maior que o devido (R$ 9500 em centavos)." };
    await renderPage();
    await waitFor(() =>
      expect(buttons(container, "Registrar pagamento no balcão")).toHaveLength(1),
    );
    await act(async () => buttons(container, "Registrar pagamento no balcão")[0]?.click());
    await act(async () => {
      setValue(field<HTMLSelectElement>(container, "Forma de pagamento"), "PIX");
      setValue(field<HTMLInputElement>(container, "Valor recebido"), "100,00");
    });
    await act(async () => buttons(container, "Confirmar pagamento")[0]?.click());
    await waitFor(() =>
      expect(container.querySelector('[role="alert"]')?.textContent).toContain(
        "O valor passa do que é devido hoje (R$ 95,00, com multa e juros).",
      ),
    );
  });

  it("sem finance.write a lista aparece sem o botão", async () => {
    state.permissions = ["finance.read"];
    await renderPage();
    await waitFor(() => expect(container.textContent).toContain("Mensalidade 10/2026"));
    await waitFor(() => expect(tables).toContain("organization_memberships"));
    expect(buttons(container, "Registrar pagamento no balcão")).toHaveLength(0);
  });

  it("Celomar não vê mensalidades do plano nem a baixa no balcão", async () => {
    state.profile = "celomar";
    await renderPage();
    const text = container.textContent ?? "";
    expect(text).not.toContain("Mensalidades do plano");
    expect(text).not.toContain("balcão");
    expect(tables).not.toContain("customer_accounts");
    expect(tables).not.toContain("receivable_obligations");
  });
});

describe("regras da baixa manual", () => {
  const today = "2026-10-19";
  const base = {
    amount: "89,90",
    paidDate: today,
    paymentMethod: "PIX" as const,
    channel: "COUNTER" as const,
    collectedBy: "",
    receiptNumber: "",
    notes: "",
  };

  it("aceita o pagamento de hoje e recusa data futura ou antiga demais", () => {
    expect(validateOfflinePayment(base, today)).toEqual({ errors: {}, amountCents: 8990 });
    expect(validateOfflinePayment({ ...base, paidDate: "2026-10-20" }, today).errors.paidDate).toBe(
      "A data do pagamento não pode ser no futuro.",
    );
    expect(validateOfflinePayment({ ...base, paidDate: "2026-09-01" }, today).errors.paidDate).toBe(
      "Pagamento com mais de 31 dias: registre com o financeiro.",
    );
    expect(validateOfflinePayment({ ...base, amount: "0" }, today).errors.amount).toBeDefined();
  });

  it("usa o momento atual para hoje e meio-dia de São Paulo para dias anteriores", () => {
    const now = new Date("2026-10-19T13:00:00Z");
    expect(paidAtFor(today, today, now)).toBe("2026-10-19T13:00:00.000Z");
    expect(paidAtFor("2026-10-18", today, now)).toBe("2026-10-18T12:00:00-03:00");
  });

  it("traduz permissão negada e mantém as mensagens do comando", () => {
    expect(offlinePaymentError({ code: "42501", message: "permission denied" }).message).toBe(
      "Você não tem permissão para registrar pagamento no balcão.",
    );
    expect(
      offlinePaymentError({ code: "23505", message: "mensalidade já está paga." }).message,
    ).toBe("Mensalidade já está paga.");
  });
});
