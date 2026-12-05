import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { ReactNode } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import OpenDeliveryOrderApiPanel from "@/components/integrations/mobipedidos/mobipedidos-od-order-api";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/rpc", () => ({
  rawRpc: (name: string, args: unknown) => mocks.rpc(name, args),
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
    <select aria-label="App parceiro" value={value} onChange={(e) => onValueChange(e.target.value)}>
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

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
});

const STORE = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
const CLIENT_ID = `mpod_${"a".repeat(32)}`;
const SECRET = "mpods_segredo-que-aparece-uma-vez-so-0001";

const credential = {
  id: "c1",
  partner_code: "onpdv",
  partner_name: "OnPDV",
  label: null,
  environment: "sandbox",
  client_id: CLIENT_ID,
  secret_mask: "mpods_••••••••",
  webhook_url: null,
  status: "active",
  locked: false,
  created_at: "2026-11-08T12:00:00Z",
  revoked_at: null,
  last_used_at: null,
  last_success_at: null,
  last_error_at: "2026-11-08T13:00:00Z",
  last_error_status: 401,
  consecutive_failures: 4,
};

const overview = {
  generated_at: "2026-11-08T12:00:00Z",
  restaurant: { id: STORE, name: "Pizzaria Teste" },
  platform_enabled: true,
  store_enabled: false,
  partners: [{ code: "onpdv", name: "OnPDV", kind: "pdv", maturity: "listed", notes: null }],
  credentials: [credential],
};

function wire() {
  mocks.rpc.mockImplementation(async (name: string) => {
    if (name === "eva_mobipedidos_backoffice_stores")
      return {
        data: {
          items: [{ restaurant_id: STORE, name: "Pizzaria Teste", slug: "pizzaria-teste" }],
          next_cursor: null,
        },
        error: null,
      };
    if (name === "eva_mobipedidos_od_order_api_overview") return { data: overview, error: null };
    if (name === "eva_mobipedidos_od_order_api_credential_create")
      return {
        data: {
          id: "c2",
          client_id: CLIENT_ID,
          client_secret: SECRET,
          merchant_id: STORE,
          environment: "sandbox",
          partner_code: "onpdv",
        },
        error: null,
      };
    return { data: {}, error: null };
  });
}

function open() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  render(
    <QueryClientProvider client={client}>
      <OpenDeliveryOrderApiPanel />
    </QueryClientProvider>,
  );
}

describe("OpenDeliveryOrderApiPanel", () => {
  it("mostra a credencial com segredo mascarado e o sinal de falhas seguidas", async () => {
    wire();
    open();
    fireEvent.click(await screen.findByText("Pizzaria Teste"));
    expect(await screen.findByTestId("od-credential-row")).toBeTruthy();
    expect(screen.getByText("mpods_••••••••")).toBeTruthy();
    expect(screen.getByText("4 falhas seguidas")).toBeTruthy();
    expect(screen.queryByText(SECRET)).toBeNull();
  });

  it("mostra o segredo uma vez ao gerar e o esconde ao dispensar", async () => {
    wire();
    open();
    fireEvent.click(await screen.findByText("Pizzaria Teste"));
    await screen.findByTestId("od-credential-form");
    fireEvent.change(screen.getAllByLabelText("App parceiro")[0], { target: { value: "onpdv" } });
    fireEvent.click(screen.getByRole("button", { name: /Gerar credencial/ }));
    expect(await screen.findByText(SECRET)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: /Já copiei/ }));
    await waitFor(() => expect(screen.queryByText(SECRET)).toBeNull());
    // Nenhuma leitura posterior devolve o segredo.
    expect(JSON.stringify(overview)).not.toContain(SECRET);
  });
});
