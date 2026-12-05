import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const rawRpc = vi.hoisted(() => vi.fn());
const runtime = vi.hoisted(() => ({
  data: {
    empresaId: "emp",
    featureFlags: { "eva.vender_campo": true } as Record<string, boolean>,
  },
  isLoading: false,
  isError: false,
}));
vi.mock("@/integrations/supabase/rpc", () => ({ rawRpc }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime: () => runtime }));

import { MOCK_FIELD_SALES, MOCK_FIELD_TODAY } from "@/components/eva/vender/mock";
import { FieldQrPanel } from "@/components/eva/vender/campo/FieldQrPanel";
import { FieldSaleStatus } from "@/components/eva/vender/campo/FieldSaleStatus";
import { FieldLeadNote } from "@/components/eva/vender/campo/FieldLeadNote";
import VenderCampoV11Page from "@/pages/v11/VenderCampoV11Page";
import { RPC } from "@/lib/eva/vender/contract";

function respond(overrides: Partial<Record<string, unknown>> = {}) {
  const table: Record<string, unknown> = {
    [RPC.fieldMissionToday]: MOCK_FIELD_TODAY,
    [RPC.fieldSalesToday]: MOCK_FIELD_SALES,
    eva_field_seller_code: "ABC123",
    [RPC.fieldCheckin]: null,
    [RPC.fieldVisitSetStatus]: null,
    ...overrides,
  };
  rawRpc.mockImplementation(async (name: string) => ({ data: table[name] ?? null, error: null }));
}

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <VenderCampoV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => cleanup());

beforeEach(() => {
  rawRpc.mockReset();
  window.localStorage.clear();
  window.sessionStorage.clear();
  runtime.data.featureFlags = { "eva.vender_campo": true };
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
});

describe("VenderCampoV11Page", () => {
  it("mostra a missão, as visitas, o QR e as vendas do mock", async () => {
    respond();
    renderPage();
    expect(await screen.findByText("Araucária / PR")).toBeInTheDocument();
    expect(screen.getByText("Equipe Campo 1")).toBeInTheDocument();
    expect(screen.getByText("3 de 12 vendas")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Estou em campo" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Venda na porta" })).toBeInTheDocument();
    expect(screen.getByText("Ana Souza")).toBeInTheDocument();
    expect(screen.getByText("Rua das Flores, 120, Centro")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Abrir rota até Ana Souza/ })).toHaveAttribute(
      "href",
      expect.stringContaining("google.com/maps/dir/?api=1&destination="),
    );
    expect(screen.getByRole("link", { name: /Ligar para Ana Souza/ })).toHaveAttribute(
      "href",
      "tel:+5541999990000",
    );
    fireEvent.click(await screen.findByRole("button", { name: "Mostrar QR" }));
    expect(await screen.findByRole("img", { name: /QR para o cliente/ })).toBeInTheDocument();
    expect(screen.getByText("Minhas vendas de hoje")).toBeInTheDocument();
    expect(screen.getByText("Padaria Pão Quente")).toBeInTheDocument();
    expect(screen.getByText("Comissão prevista")).toBeInTheDocument();
    expect(screen.queryByText(/PIX/)).not.toBeInTheDocument();
  });

  it("status da visita em um toque", async () => {
    respond();
    renderPage();
    fireEvent.click(await screen.findByRole("button", { name: "Vendi" }));
    await waitFor(() =>
      expect(rawRpc).toHaveBeenCalledWith(
        RPC.fieldVisitSetStatus,
        expect.objectContaining({ p_status: "sold" }),
      ),
    );
  });

  it("check-in pede a posição só depois do toque e funciona sem ela", async () => {
    respond();
    renderPage();
    fireEvent.click(await screen.findByRole("button", { name: "Estou em campo" }));
    expect(screen.getByText("Usamos sua posição só durante a missão.")).toBeInTheDocument();
    expect(rawRpc).not.toHaveBeenCalledWith(RPC.fieldCheckin, expect.anything());
    fireEvent.click(screen.getByRole("button", { name: "Continuar sem posição" }));
    await waitFor(() =>
      expect(rawRpc).toHaveBeenCalledWith(
        RPC.fieldCheckin,
        expect.objectContaining({ p_mission_id: MOCK_FIELD_TODAY.mission?.missionId, p_lat: null }),
      ),
    );
  });

  it.each([
    ["enabled=false", { [RPC.fieldMissionToday]: { enabled: false, mission: null, visits: [] } }],
    ["RPC ausente", { [RPC.fieldMissionToday]: null }],
  ])("sem missão (%s): estado vazio, sem erro", async (_n, table) => {
    respond(table);
    renderPage();
    expect(await screen.findByText("Você não tem missão hoje")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("flag desligada: não chama nada", async () => {
    runtime.data.featureFlags = {};
    renderPage();
    expect(await screen.findByText("O modo Campo ainda não está liberado")).toBeInTheDocument();
    expect(rawRpc).not.toHaveBeenCalled();
  });

  it("sem internet ao carregar: aviso claro e Tentar novamente", async () => {
    rawRpc.mockResolvedValue({ data: null, error: { message: "TypeError: Failed to fetch" } });
    renderPage();
    expect(await screen.findByText("Sem internet. Tente de novo")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Tentar novamente" })).toBeInTheDocument();
  });
});

describe("FieldLeadNote (fluxo offline)", () => {
  it("guarda o rascunho, avisa sem internet e não envia", async () => {
    rawRpc.mockResolvedValue({ data: { status: "criado" }, error: null });
    vi.spyOn(navigator, "onLine", "get").mockReturnValue(false);
    render(<FieldLeadNote empresaId="emp" />);
    fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Maria" } });
    fireEvent.change(screen.getByLabelText("WhatsApp"), { target: { value: "41988887777" } });
    expect(JSON.parse(window.sessionStorage.getItem("eva.campo.lead-rascunho") ?? "{}")).toEqual({
      name: "Maria",
      phoneLast4: "7777",
    });
    expect(window.localStorage.getItem("eva.campo.lead-rascunho")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Anotar contato" }));
    expect(screen.getAllByText("Sem internet. Tente de novo").length).toBeGreaterThan(0);
    expect(rawRpc).not.toHaveBeenCalled();
  });

  it("online: envia e limpa o rascunho", async () => {
    rawRpc.mockResolvedValue({ data: { status: "criado", leadId: "x" }, error: null });
    render(<FieldLeadNote empresaId="emp" />);
    fireEvent.change(screen.getByLabelText("Nome"), { target: { value: "Maria" } });
    fireEvent.change(screen.getByLabelText("WhatsApp"), { target: { value: "41988887777" } });
    fireEvent.click(screen.getByRole("button", { name: "Anotar contato" }));
    expect(await screen.findByText(/Contato anotado/)).toBeInTheDocument();
    expect(window.sessionStorage.getItem("eva.campo.lead-rascunho")).toBeNull();
  });
});

describe("QR plano B", () => {
  const seller = { code: "ABC123", chipDigits: null };

  it("recolhido por padrão; em destaque quando a Eva não conseguiu falar", () => {
    const { unmount } = render(<FieldQrPanel products={["MOBIMEDICAL"]} seller={seller} />);
    expect(screen.getByRole("button", { name: "Mostrar QR" })).toBeInTheDocument();
    expect(screen.queryByRole("img")).not.toBeInTheDocument();
    unmount();
    render(<FieldQrPanel products={["MOBIMEDICAL"]} seller={seller} highlight />);
    expect(screen.getByText(/Plano B/)).toBeInTheDocument();
    expect(screen.getByRole("img", { name: /QR para o cliente/ })).toBeInTheDocument();
  });

  it("copia o convite", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    render(<FieldQrPanel products={["MOBIMEDICAL"]} seller={seller} highlight />);
    fireEvent.click(screen.getByRole("button", { name: "Copiar convite" }));
    await waitFor(() => expect(writeText).toHaveBeenCalledWith(expect.stringContaining("wa.me")));
    expect(await screen.findByText(/Convite copiado/)).toBeInTheDocument();
  });
});

describe("FieldSaleStatus", () => {
  it("mostra a etapa atual", () => {
    render(
      <MemoryRouter>
        <FieldSaleStatus leadId="l1" stage={1} loading={false} onDismiss={() => {}} />
      </MemoryRouter>,
    );
    expect(
      screen.getByText("Proposta enviada, a Eva está confirmando com o cliente").closest("li"),
    ).toHaveAttribute("aria-current", "step");
    expect(screen.getByText("Venda criada")).toBeInTheDocument();
  });

  it("sem proposta: Venda registrada com botão Enviar proposta", () => {
    render(
      <MemoryRouter>
        <FieldSaleStatus leadId="l1" stage={0} loading={false} onDismiss={() => {}} />
      </MemoryRouter>,
    );
    expect(screen.getByText("Venda registrada")).toBeInTheDocument();
    expect(
      screen.getByText("Falta enviar a proposta: é ela que a Eva confirma com o cliente."),
    ).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Enviar proposta" })).toHaveAttribute(
      "href",
      "/vender/l1?aba=venda",
    );
  });
});
