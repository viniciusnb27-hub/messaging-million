import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NovaVendaSheet } from "@/components/eva/vender/NovaVendaSheet";
import { clearDraftMemo } from "@/lib/eva/vender/nova-venda-steps";
import { peekPrefill } from "@/lib/eva/vendedor-nova-venda";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (name: string, args: unknown) => mocks.rpc(name, args) },
}));

// Costuras da frente D ainda são esqueleto: versões mínimas para exercitar o fluxo.
vi.mock("@/components/eva/vender/ProductPicker", () => ({
  ProductPicker: ({ value, onChange }: { value: string | null; onChange: (c: never) => void }) => (
    <div role="radiogroup" aria-label="Produto">
      {["MOBIMEDICAL", "MOBIPEDIDOS"].map((code) => (
        <button
          key={code}
          type="button"
          role="radio"
          aria-checked={value === code}
          onClick={() => onChange(code as never)}
        >
          {code}
        </button>
      ))}
    </div>
  ),
}));
vi.mock("@/components/eva/vender/PlanPicker", () => ({
  PlanPicker: ({
    plans,
    onChange,
  }: {
    plans: { planCode: string; label: string }[];
    onChange: (c: string) => void;
  }) => (
    <div role="radiogroup" aria-label="Plano">
      {plans.map((p) => (
        <button key={p.planCode} type="button" role="radio" onClick={() => onChange(p.planCode)}>
          {p.label}
        </button>
      ))}
    </div>
  ),
}));
vi.mock("@/components/eva/vender/CustomerForm", () => ({
  CustomerForm: ({
    value,
    onChange,
  }: {
    value: { name: string; document: string; phone: string };
    onChange: (v: unknown) => void;
  }) => (
    <div>
      <label>
        Nome do cliente
        <input value={value.name} onChange={(e) => onChange({ ...value, name: e.target.value })} />
      </label>
      <label>
        WhatsApp
        <input value={value.phone} readOnly />
      </label>
      <label>
        CPF ou CNPJ
        <input
          value={value.document}
          onChange={(e) => onChange({ ...value, document: e.target.value })}
        />
      </label>
    </div>
  ),
}));

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const LEAD = "22222222-2222-4222-8222-222222222222";

function Probe() {
  const l = useLocation();
  return <p data-testid="local">{`${l.pathname}${l.search}`}</p>;
}

function renderSheet(props: Partial<React.ComponentProps<typeof NovaVendaSheet>> = {}) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const onOpenChange = vi.fn();
  render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/vender"]}>
        <Routes>
          <Route
            path="*"
            element={
              <>
                <NovaVendaSheet open onOpenChange={onOpenChange} empresaId={EMPRESA} {...props} />
                <Probe />
              </>
            }
          />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
  return { onOpenChange };
}

function answer(checar: unknown, criar?: unknown) {
  mocks.rpc.mockImplementation((name: string) => {
    if (name === "eva_vendedor_venda_checar") return Promise.resolve({ data: checar, error: null });
    if (name === "eva_seller_proposal_quote")
      return Promise.resolve({
        data: { lives: 1, monthlyAmountCents: 3990, unitAmountCents: 3990 },
        error: null,
      });
    if (name === "eva_vendedor_venda_criar")
      return Promise.resolve({ data: criar ?? null, error: null });
    return Promise.resolve({ data: null, error: { message: "inesperado" } });
  });
}

const typePhone = () =>
  fireEvent.change(screen.getByLabelText("WhatsApp do cliente"), {
    target: { value: "41999990000" },
  });
const next = () => fireEvent.click(screen.getByRole("button", { name: /continuar/i }));

beforeEach(() => {
  mocks.rpc.mockReset();
  clearDraftMemo();
  window.sessionStorage.clear();
});
afterEach(cleanup);

describe("NovaVendaSheet", () => {
  it("um toque em Continuar confere o número e já avança", async () => {
    mocks.rpc.mockImplementation((name: string) =>
      name === "eva_vendedor_venda_checar"
        ? new Promise((resolve) =>
            setTimeout(() => resolve({ data: { status: "livre" }, error: null }), 30),
          )
        : Promise.resolve({ data: null, error: { message: "inesperado" } }),
    );
    renderSheet();
    typePhone();
    next();
    expect(await screen.findByText(/Passo 2 de 3/)).toBeInTheDocument();
  });

  it("o WhatsApp do passo 1 já vem preenchido no passo 3", async () => {
    answer({ status: "livre", whatsappValidado: true });
    renderSheet();
    typePhone();
    await screen.findByText(/Número livre/);
    next();
    fireEvent.click(await screen.findByRole("radio", { name: "Individual" }));
    next();
    expect(await screen.findByLabelText("WhatsApp")).toHaveValue("41999990000");
  });

  it("checa o número ao completar e libera o passo 2 quando livre", async () => {
    answer({ status: "livre", whatsappValidado: true });
    renderSheet();
    expect(screen.getByRole("button", { name: /continuar/i })).toBeDisabled();
    typePhone();
    expect(screen.getByLabelText("WhatsApp do cliente")).toHaveValue("(41) 99999-0000");
    await screen.findByText(/Número livre/);
    next();
    expect(await screen.findByText(/Passo 2 de 3/)).toBeInTheDocument();
  });

  it("número de outro vendedor: bloqueia e oferece pedir ao supervisor", async () => {
    answer({ status: "outro" });
    renderSheet();
    typePhone();
    expect(await screen.findByRole("button", { name: "Pedir ao supervisor" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /continuar/i })).toBeDisabled();
  });

  it("número bloqueado (SAIR): mostra aviso e não avança", async () => {
    answer({ status: "bloqueado" });
    renderSheet();
    typePhone();
    expect(await screen.findByText(/pediu para não receber/)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /continuar/i })).toBeDisabled();
  });

  it("já é meu: abre o lead na aba Venda", async () => {
    answer({ status: "meu", leadId: LEAD });
    renderSheet();
    typePhone();
    fireEvent.click(await screen.findByRole("button", { name: "Abrir o cliente" }));
    await waitFor(() =>
      expect(screen.getByTestId("local")).toHaveTextContent(`/vender/${LEAD}?aba=venda`),
    );
  });

  it("criação feliz: 3 passos, RPC com produto e origem, prefill e navegação", async () => {
    answer(
      { status: "livre", whatsappValidado: true },
      { status: "criado", leadId: LEAD, whatsappValidado: true },
    );
    renderSheet({ origin: "field" });
    expect(screen.getByText("Venda na porta")).toBeInTheDocument();
    typePhone();
    await screen.findByText(/Número livre/);
    next();
    fireEvent.click(await screen.findByRole("radio", { name: "MOBIPEDIDOS" }));
    fireEvent.click(screen.getByRole("radio", { name: "MOBIMEDICAL" }));
    next();
    expect(await screen.findByText("Escolha o plano.")).toBeInTheDocument();
    fireEvent.click(await screen.findByRole("radio", { name: "Individual" }));
    expect(await screen.findByText(/R\$\s*39,90\/mês/)).toBeInTheDocument();
    next();
    fireEvent.change(await screen.findByLabelText("Nome do cliente"), {
      target: { value: "Ana Souza" },
    });
    fireEvent.change(screen.getByLabelText("CPF ou CNPJ"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Registrar venda" }));
    await waitFor(() =>
      expect(screen.getByTestId("local")).toHaveTextContent(`/vender/${LEAD}?aba=venda`),
    );
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_vendedor_venda_criar",
      expect.objectContaining({
        p_nome: "Ana Souza",
        p_product_code: "MOBIMEDICAL",
        p_origem: "pap",
      }),
    );
    expect(peekPrefill(LEAD)).toMatchObject({ name: "Ana Souza", document: "52998224725" });
    // O CPF nunca vai para o storage do navegador.
    expect(window.sessionStorage.getItem(`eva.nova-venda.prefill.${LEAD}`)).not.toContain(
      "52998224725",
    );
  });

  it("usa onCreated em vez de navegar", async () => {
    answer(
      { status: "livre", whatsappValidado: false },
      { status: "criado", leadId: LEAD, whatsappValidado: false },
    );
    const onCreated = vi.fn();
    renderSheet({ onCreated });
    typePhone();
    await screen.findByText(/Número livre/);
    next();
    fireEvent.click(await screen.findByRole("radio", { name: "Individual" }));
    next();
    fireEvent.change(await screen.findByLabelText("Nome do cliente"), { target: { value: "Ana" } });
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    await waitFor(() => expect(onCreated).toHaveBeenCalledWith(LEAD));
    expect(screen.getByTestId("local").textContent).not.toContain(LEAD);
  });

  it("nome vazio no passo 3 não cria", async () => {
    answer({ status: "livre", whatsappValidado: true });
    renderSheet();
    typePhone();
    await screen.findByText(/Número livre/);
    next();
    fireEvent.click(await screen.findByRole("radio", { name: "Individual" }));
    next();
    await screen.findByLabelText("Nome do cliente");
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    expect(await screen.findByText("Informe o nome do cliente.")).toBeInTheDocument();
    expect(mocks.rpc).not.toHaveBeenCalledWith("eva_vendedor_venda_criar", expect.anything());
  });

  it("fechar com dados pede confirmação; vazio fecha direto", async () => {
    const first = renderSheet();
    fireEvent.click(screen.getByRole("button", { name: "Cancelar" }));
    expect(first.onOpenChange).toHaveBeenCalledWith(false);
    cleanup();

    answer({ status: "outro" });
    const second = renderSheet();
    typePhone();
    fireEvent.click(screen.getByRole("button", { name: "Cancelar" }));
    expect(await screen.findByText("Fechar esta venda?")).toBeInTheDocument();
    expect(second.onOpenChange).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Fechar e guardar" }));
    expect(second.onOpenChange).toHaveBeenCalledWith(false);
  });
});
