import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes, useLocation } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { NovaVendaDialog } from "@/components/eva/NovaVendaDialog";
import {
  EMPTY_NOVA_VENDA_FORM,
  AVISO_SEM_CONVERSA,
  clearPrefill,
  documentLooksValid,
  parseNovaVendaResultado,
  peekPrefill,
  phoneLooksValid,
  quoteArgsFor,
  savePrefill,
  validateNovaVenda,
} from "@/lib/eva/vendedor-nova-venda";
import { SemConversaAviso } from "@/components/crm/lead-tabs/SemConversaAviso";

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (name: string, args: unknown) => mocks.rpc(name, args) },
}));

const EMPRESA = "11111111-1111-4111-8111-111111111111";
const LEAD = "22222222-2222-4222-8222-222222222222";

function Probe() {
  const location = useLocation();
  return <p data-testid="local">{`${location.pathname}${location.search}`}</p>;
}

function renderDialog() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={["/crm/meu-dia"]}>
        <Routes>
          <Route
            path="*"
            element={
              <>
                <NovaVendaDialog open onOpenChange={() => undefined} empresaId={EMPRESA} />
                <Probe />
              </>
            }
          />
        </Routes>
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

const quote = {
  lives: 1,
  monthlyAmountCents: 3990,
  unitAmountCents: 3990,
  extraPersonAmountCents: null,
  extraPersonMaxLives: null,
};

function answer(criar: unknown) {
  mocks.rpc.mockImplementation((name: string) => {
    if (name === "eva_seller_proposal_quote") return Promise.resolve({ data: quote, error: null });
    if (name === "eva_vendedor_venda_criar") return Promise.resolve({ data: criar, error: null });
    return Promise.resolve({ data: null, error: { message: "inesperado" } });
  });
}

function fill(name: string, phone: string) {
  fireEvent.change(screen.getByLabelText("Nome do cliente"), { target: { value: name } });
  fireEvent.change(screen.getByLabelText("WhatsApp"), { target: { value: phone } });
}

beforeEach(() => {
  mocks.rpc.mockReset();
  window.sessionStorage.clear();
});
afterEach(cleanup);

describe("regras puras do formulário", () => {
  it("nome e WhatsApp são obrigatórios; CPF/CNPJ é opcional", () => {
    expect(validateNovaVenda(EMPTY_NOVA_VENDA_FORM)).toEqual({
      name: "Informe o nome do cliente.",
      phone: "Informe o WhatsApp do cliente.",
    });
    expect(
      validateNovaVenda({ ...EMPTY_NOVA_VENDA_FORM, name: "Ana", phone: "(41) 99999-0000" }),
    ).toEqual({});
    expect(
      validateNovaVenda({
        ...EMPTY_NOVA_VENDA_FORM,
        name: "Ana",
        phone: "123",
        document: "12345",
      }),
    ).toEqual({ phone: "WhatsApp inválido. Use DDD e número.", document: "CPF ou CNPJ inválido." });
  });

  it("aceita telefone com ou sem 55 e CPF/CNPJ só com 11 ou 14 caracteres", () => {
    expect(phoneLooksValid("+55 41 99999-0000")).toBe(true);
    expect(phoneLooksValid("4133334444")).toBe(true);
    expect(phoneLooksValid("99999")).toBe(false);
    expect(documentLooksValid("")).toBe(true);
    expect(documentLooksValid("529.982.247-25")).toBe(true);
    expect(documentLooksValid("12.ABC.345/01DE-35")).toBe(true);
    expect(documentLooksValid("1234567")).toBe(false);
  });

  it("monta os argumentos da cotação do servidor por tipo, plano e vidas", () => {
    expect(quoteArgsFor(EMPTY_NOVA_VENDA_FORM)).toEqual({
      kind: "PERSON",
      plan: "INDIVIDUAL",
      lives: null,
    });
    expect(quoteArgsFor({ ...EMPTY_NOVA_VENDA_FORM, plan: "FAMILY", lives: 3 }).lives).toBeNull();
    expect(quoteArgsFor({ ...EMPTY_NOVA_VENDA_FORM, plan: "FAMILY", lives: 5 }).lives).toBe(5);
    expect(quoteArgsFor({ ...EMPTY_NOVA_VENDA_FORM, kind: "COMPANY", lives: 12 })).toEqual({
      kind: "COMPANY",
      plan: "COMPANY_LIVES",
      lives: 12,
    });
  });

  it("só aceita as respostas conhecidas do servidor", () => {
    expect(parseNovaVendaResultado({ status: "outro" })).toEqual({ status: "outro" });
    expect(parseNovaVendaResultado({ status: "meu", leadId: LEAD })).toEqual({
      status: "meu",
      leadId: LEAD,
    });
    expect(parseNovaVendaResultado({ status: "meu", leadId: "x" })).toBeNull();
    expect(parseNovaVendaResultado({ status: "qualquer" })).toBeNull();
  });

  it("o documento passa pela sessão do navegador e some quando limpo", () => {
    savePrefill(LEAD, {
      kind: "PERSON",
      plan: "DUAL",
      lives: 2,
      document: "52998224725",
      name: "Ana",
      semConversa: true,
    });
    expect(peekPrefill(LEAD)?.plan).toBe("DUAL");
    clearPrefill(LEAD);
    expect(peekPrefill(LEAD)).toBeNull();
  });
});

describe("Nova venda (formulário)", () => {
  it("não chama o servidor sem nome e WhatsApp", async () => {
    answer({ status: "criado", leadId: LEAD, whatsappValidado: false });
    renderDialog();
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    expect(await screen.findByText("Informe o nome do cliente.")).toBeTruthy();
    expect(screen.getByText("Informe o WhatsApp do cliente.")).toBeTruthy();
    expect(mocks.rpc).not.toHaveBeenCalledWith("eva_vendedor_venda_criar", expect.anything());
  });

  it("mostra o preço da cotação do servidor, sem calcular na tela", async () => {
    answer({ status: "outro" });
    renderDialog();
    expect(await screen.findByText(/39,90/)).toBeTruthy();
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_seller_proposal_quote",
      expect.objectContaining({ p_plan_code: "INDIVIDUAL", p_customer_kind: "PERSON" }),
    );
  });

  it("cria, guarda plano/documento na sessão e abre o lead na aba Venda", async () => {
    answer({ status: "criado", leadId: LEAD, whatsappValidado: false });
    renderDialog();
    fill("Ana Souza", "(41) 99999-0000");
    fireEvent.change(screen.getByLabelText("CPF ou CNPJ (opcional)"), {
      target: { value: "529.982.247-25" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    await waitFor(() =>
      expect(screen.getByTestId("local").textContent).toBe(`/crm?lead=${LEAD}&aba=venda`),
    );
    expect(mocks.rpc).toHaveBeenCalledWith(
      "eva_vendedor_venda_criar",
      expect.objectContaining({
        p_empresa_id: EMPRESA,
        p_nome: "Ana Souza",
        p_documento: "529.982.247-25",
      }),
    );
    expect(peekPrefill(LEAD)).toMatchObject({
      document: "52998224725",
      plan: "INDIVIDUAL",
      semConversa: true,
    });
  });

  it("duplicado de outro vendedor: avisa sem dizer de quem é e oferece pedir ao supervisor", async () => {
    answer({ status: "outro" });
    renderDialog();
    fill("Ana Souza", "(41) 99999-0000");
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    expect(await screen.findByText("Esse cliente já existe")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Pedir ao supervisor" })).toBeTruthy();
    expect(screen.getByTestId("local").textContent).toBe("/crm/meu-dia");
    expect(screen.queryByText(/vendedor [A-Z]/)).toBeNull();
  });

  it("duplicado do próprio vendedor: abre o lead dele", async () => {
    answer({ status: "meu", leadId: LEAD });
    renderDialog();
    fill("Ana Souza", "(41) 99999-0000");
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    await waitFor(() =>
      expect(screen.getByTestId("local").textContent).toBe(`/crm?lead=${LEAD}&aba=venda`),
    );
  });

  it("número bloqueado: avisa e não abre lead nenhum", async () => {
    answer({ status: "bloqueado" });
    renderDialog();
    fill("Ana Souza", "(41) 99999-0000");
    fireEvent.click(screen.getByRole("button", { name: "Criar venda" }));
    expect(await screen.findByText(/pediu para não receber mensagens/)).toBeTruthy();
    expect(screen.getByTestId("local").textContent).toBe("/crm/meu-dia");
  });
});

describe("aviso de cliente que nunca escreveu", () => {
  it("explica a regra e oferece Copiar link", () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    render(<SemConversaAviso />);
    expect(screen.getByText(AVISO_SEM_CONVERSA)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Copiar link" }));
    expect(writeText).toHaveBeenCalledWith(expect.stringMatching(/^https:\/\//));
  });
});
