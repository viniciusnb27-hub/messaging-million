import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import NfseV11Page from "@/pages/v11/NfseV11Page";

const mocks = vi.hoisted(() => ({
  overview: { data: undefined as unknown, isLoading: false, isError: false },
  command: vi.fn(async () => ({ status: "PENDENTE" })),
}));

vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: () => ({
    ...mocks.overview,
    error: null,
    refetch: vi.fn(),
  }),
  callEvaV11Command: (...args: unknown[]) =>
    (mocks.command as (...a: unknown[]) => unknown)(...args),
  callEvaV11ReadModel: vi.fn(async () => null),
}));
vi.mock("@/stores/authStore", () => ({
  useAuthStore: (selector: (state: { user: { id: string } }) => unknown) =>
    selector({ user: { id: "user-1" } }),
}));
vi.mock("@/lib/empresa-selection", () => ({ getSelectedEmpresaId: () => "empresa-1" }));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

afterEach(() => {
  cleanup();
  mocks.command.mockClear();
});

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <NfseV11Page />
    </QueryClientProvider>,
  );
}

const withInvoices = (canManage: boolean) => ({
  flagEnabled: false,
  settingsReady: false,
  canManage,
  settings: { ambiente: "HOMOLOGACAO", service_description: "Serviços de telemedicina online" },
  summary: { pendente: 0, emitida: 1, erro: 1, cancelada: 0, emittedCents: 3990 },
  invoices: [
    {
      id: "n1",
      status: "EMITIDA",
      amountCents: 3990,
      tomadorName: "Ana Pagante",
      tomadorDocMasked: "***.982.247-**",
      invoiceNumber: "1000",
      hasPdf: true,
      hasXml: true,
    },
    {
      id: "n2",
      status: "ERRO",
      amountCents: 3990,
      tomadorName: "Bruno Erro",
      tomadorDocMasked: null,
      reasonMessage: "O cadastro do cliente não tem CPF ou CNPJ válido.",
    },
  ],
});

describe("tela de notas fiscais", () => {
  it("com resposta vazia mostra o estado vazio e a emissão desligada", () => {
    mocks.overview = { data: {}, isLoading: false, isError: false };
    renderPage();
    expect(screen.getByText("Nenhuma nota por enquanto")).toBeTruthy();
    expect(screen.getByText("Desligada")).toBeTruthy();
    expect(screen.getByText(/A emissão automática está desligada/)).toBeTruthy();
  });

  it("lista as notas, mostra só o documento mascarado e deixa reemitir quem gere o financeiro", async () => {
    mocks.overview = { data: withInvoices(true), isLoading: false, isError: false };
    renderPage();
    expect(screen.getAllByText("Ana Pagante").length).toBeGreaterThan(0);
    expect(screen.getAllByText("***.982.247-**").length).toBeGreaterThan(0);
    expect(document.body.textContent).not.toContain("52998224725");
    expect(screen.getAllByText("Baixar PDF").length).toBeGreaterThan(0);
    const reissue = screen.getAllByRole("button", { name: /Reemitir/ })[0];
    fireEvent.click(reissue);
    await waitFor(() =>
      expect(mocks.command).toHaveBeenCalledWith("eva_nfse_retry", {
        p_empresa_id: "empresa-1",
        p_invoice_id: "n2",
      }),
    );
  });

  it("sem permissão de gerir, não mostra Reemitir nem o botão de salvar", () => {
    mocks.overview = { data: withInvoices(false), isLoading: false, isError: false };
    renderPage();
    expect(screen.queryAllByRole("button", { name: /Reemitir/ })).toHaveLength(0);
    expect(screen.queryByRole("button", { name: "Salvar configuração" })).toBeNull();
  });

  it("todo campo da configuração tem rótulo", () => {
    mocks.overview = { data: withInvoices(true), isLoading: false, isError: false };
    renderPage();
    for (const label of [
      "CNPJ do prestador",
      "Inscrição municipal",
      "Código do serviço",
      "CNAE",
      "Alíquota de ISS (%)",
      "Descrição padrão do serviço",
      "Emitir a partir de",
    ]) {
      expect(screen.getByLabelText(label)).toBeTruthy();
    }
  });
});
