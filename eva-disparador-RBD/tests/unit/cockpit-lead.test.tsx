import { webcrypto } from "node:crypto";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { LeadCockpit, type CockpitLead } from "@/components/eva/vender/LeadCockpit";
import { MOCK_EMPRESA_ID, MOCK_LEAD_CARDS, MOCK_LEAD_ID } from "@/components/eva/vender/mock";
import type { HandoffBrief } from "@/lib/eva/seller-handoff-client";
import { OPEN_LEADS_STORAGE_KEY, type CockpitTab } from "@/lib/eva/vender/contract";
import VenderLeadV11Page from "@/pages/v11/VenderLeadV11Page";
import { useAuthStore } from "@/stores/authStore";
import type { User } from "@supabase/supabase-js";
import { createFakeSupabase, type FakeTables } from "./helpers/cockpit-supabase-mock";

const mocks = vi.hoisted(() => ({
  supabase: null as unknown,
  brief: null as unknown,
  command: vi.fn(),
}));
vi.mock("@/integrations/supabase/client", () => ({
  get supabase() {
    return mocks.supabase;
  },
}));
vi.mock("@/components/crm/ConversationSaleBar", () => ({ ConversationSaleBar: () => null }));
vi.mock("@/lib/eva/seller-handoff-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/seller-handoff-client")>()),
  fetchHandoffBriefs: async (_empresaId: string, leadIds: string[]) =>
    new Map(mocks.brief ? [[leadIds[0], mocks.brief as HandoffBrief]] : []),
}));
vi.mock("@/lib/eva/seller-tools-client", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/lib/eva/seller-tools-client")>()),
  fetchQuickReplies: async () => ({
    enabled: true,
    items: [{ id: "r1", teamId: null, title: "Olá", body: "Olá!", active: true }],
    canEdit: false,
    isOwner: false,
    managedTeamIds: [],
  }),
}));
vi.mock("@/lib/eva/v11/api", () => ({
  callEvaV11Command: (...args: unknown[]) => mocks.command(...args),
}));
// Costuras das frentes D e F: aqui só importa que o cockpit as monte com as props do contrato.
vi.mock("@/components/eva/vender/ProposalPanel", () => ({
  ProposalPanel: (props: { leadId: string; productCode: string | null }) => (
    <div data-testid="proposal-panel">{`${props.leadId}|${props.productCode}`}</div>
  ),
}));
vi.mock("@/components/eva/vender/ClienteTab", () => ({
  ClienteTab: (props: { leadId: string }) => <div data-testid="cliente-tab">{props.leadId}</div>,
}));

const CONVERSATION_ID = MOCK_LEAD_CARDS[0].conversationId as string;
const conversationRow = {
  id: CONVERSATION_ID,
  agent_id: "agent",
  device_id: null,
  contact_number: "5541999990000",
  contact_name: "Ana Souza",
  status: "transferred",
  agent_paused: true,
  last_message_at: "2026-11-09T12:00:00.000Z",
  agents: { name: "Eva" },
  devices: null,
};

const brief: HandoffBrief = {
  leadId: MOCK_LEAD_ID,
  contactName: "Ana Souza",
  conversationId: CONVERSATION_ID,
  transferredAt: "2026-11-09T11:00:00.000Z",
  captured: {
    vidas: "3",
    tipoCliente: "pf",
    nome: "Ana Souza",
    email: null,
    cpfMasked: null,
    cnpjMasked: null,
    empresa: null,
  },
  lastMessages: [{ role: "user", text: "Quero o plano familiar", at: "2026-11-09T11:59:00.000Z" }],
  lastCustomerMessage: "Quero o plano familiar",
  proposal: null,
  payment: null,
};

const lead: CockpitLead = {
  id: MOCK_LEAD_ID,
  contactName: "Ana Souza",
  contactNumber: "(41) 99999-0000",
  conversationId: CONVERSATION_ID,
  productCode: "MOBIMEDICAL",
};

let fake: ReturnType<typeof createFakeSupabase>;

function setup(tables: FakeTables = {}) {
  fake = createFakeSupabase({ conversations: [conversationRow], messages: [], ...tables });
  fake.rpc.mockImplementation(async (name: string) => ({
    data: name === "eva_conversation_human_send_allowed" ? true : null,
    error: null,
  }));
  mocks.supabase = fake;
}

beforeEach(() => {
  vi.stubGlobal("crypto", webcrypto);
  mocks.brief = brief;
  mocks.command.mockReset();
  mocks.command.mockResolvedValue({});
  localStorage.clear();
  sessionStorage.clear();
  useAuthStore.setState({ user: { id: "seller-1" } as User });
  setup();
});

afterEach(() => {
  cleanup();
  useAuthStore.setState({ user: null });
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

function renderCockpit(overrides: Partial<CockpitLead> = {}, tab: CockpitTab = "conversa") {
  const onTabChange = vi.fn();
  render(
    <LeadCockpit
      empresaId={MOCK_EMPRESA_ID}
      lead={{ ...lead, ...overrides }}
      tab={tab}
      onTabChange={onTabChange}
    />,
  );
  return { onTabChange };
}

describe("LeadCockpit", () => {
  it("mostra o resumo da IA fixo no topo da conversa", async () => {
    renderCockpit();
    const region = await screen.findByRole("region", { name: "Resumo da IA" });
    expect(region).toHaveTextContent("3 vidas");
    expect(region).toHaveTextContent("Sem proposta ainda");
    expect(region).toHaveTextContent("Quero o plano familiar");
  });

  it("abre o resumo para ler as últimas falas", async () => {
    renderCockpit();
    const region = await screen.findByRole("region", { name: "Resumo da IA" });
    expect(region.querySelector("ul")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "Ver mais do resumo da IA" }));
    expect(region.querySelector("ul")).toHaveTextContent("Cliente: Quero o plano familiar");
  });

  it("segue sem o resumo quando a ficha da IA falha", async () => {
    mocks.brief = null;
    renderCockpit();
    expect(await screen.findByText(/ainda não passou um resumo/)).toBeInTheDocument();
    expect(screen.getByLabelText("Histórico de mensagens")).toBeInTheDocument();
  });

  it("monta a aba Venda com as props do contrato e a aba Cliente", async () => {
    const { onTabChange } = renderCockpit({}, "venda");
    expect(await screen.findByTestId("proposal-panel")).toHaveTextContent(
      `${MOCK_LEAD_ID}|MOBIMEDICAL`,
    );
    expect(screen.queryByTestId("cliente-tab")).not.toBeInTheDocument();

    fireEvent.click(screen.getAllByRole("tab", { name: "Cliente" })[0]);
    expect(onTabChange).toHaveBeenCalledWith("cliente");
  });

  it("a aba Cliente mostra o esqueleto da frente F", async () => {
    renderCockpit({}, "cliente");
    expect(await screen.findByTestId("cliente-tab")).toHaveTextContent(MOCK_LEAD_ID);
  });

  it("Montar proposta leva para a aba Venda", async () => {
    const { onTabChange } = renderCockpit();
    await screen.findByRole("region", { name: "Resumo da IA" });
    fireEvent.click(screen.getByRole("button", { name: /Montar proposta/ }));
    expect(onTabChange).toHaveBeenCalledWith("venda");
  });

  it("lead sem conversa mostra o aviso e leva à aba Venda", async () => {
    const { onTabChange } = renderCockpit({ conversationId: null });

    expect(await screen.findByText(/ainda não falou com a Eva/)).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Copiar/ })).not.toBeInTheDocument();
    fireEvent.click(screen.getAllByRole("button", { name: /Montar proposta/ })[0]);
    expect(onTabChange).toHaveBeenCalledWith("venda");
  });

  it("marca a próxima ação em 1 toque pela RPC do vendedor", async () => {
    renderCockpit();
    await screen.findByRole("region", { name: "Resumo da IA" });
    fireEvent.click(screen.getByRole("button", { name: /^Mais$/ }));
    fireEvent.click(await screen.findByRole("button", { name: "Daqui 1 hora" }));

    await waitFor(() => expect(mocks.command).toHaveBeenCalledTimes(1));
    const [name, args] = mocks.command.mock.calls[0] as [string, Record<string, unknown>];
    expect(name).toBe("eva_seller_set_next_action");
    expect(args).toMatchObject({ p_empresa_id: MOCK_EMPRESA_ID, p_lead_id: MOCK_LEAD_ID });
    expect(new Date(String(args.p_next_action_at)).getTime()).toBeGreaterThan(Date.now());
  });
});

describe("LeadCockpit: devolver à IA", () => {
  it("usa o formulário de 3 campos, sem window.prompt, e exige todos", async () => {
    const prompt = vi.spyOn(window, "prompt");
    renderCockpit();
    await screen.findByRole("region", { name: "Resumo da IA" });

    fireEvent.click(screen.getByRole("button", { name: /^Mais$/ }));
    fireEvent.click(await screen.findByRole("button", { name: /Devolver à Eva/ }));
    const dialog = await screen.findByRole("dialog");
    fireEvent.click(
      screen.getAllByRole("button", { name: "Devolver à Eva" }).at(-1) as HTMLElement,
    );
    expect(dialog).toHaveTextContent("Conte em uma frase o que aconteceu.");
    expect(dialog).toHaveTextContent("Diga o resultado");
    expect(dialog).toHaveTextContent("Diga o que a Eva deve fazer a seguir.");
    expect(fake.rpc).not.toHaveBeenCalledWith("eva_conversation_return_to_ai", expect.anything());

    fireEvent.change(screen.getByLabelText("Resumo do atendimento"), {
      target: { value: "Cliente quer pensar" },
    });
    fireEvent.change(screen.getByLabelText("Resultado"), { target: { value: "vai pensar" } });
    fireEvent.change(screen.getByLabelText("Próxima ação da Eva"), {
      target: { value: "Chamar na sexta" },
    });
    fireEvent.click(
      screen.getAllByRole("button", { name: "Devolver à Eva" }).at(-1) as HTMLElement,
    );

    await waitFor(() =>
      expect(fake.rpc).toHaveBeenCalledWith(
        "eva_conversation_return_to_ai",
        expect.objectContaining({
          p_conversation_id: CONVERSATION_ID,
          p_summary: "Cliente quer pensar",
          p_outcome_code: "vai pensar",
          p_next_action: "Chamar na sexta",
        }),
      ),
    );
    expect(prompt).not.toHaveBeenCalled();
  });

  it("o botão fica desligado quando a IA já está no controle", async () => {
    setup({ conversations: [{ ...conversationRow, agent_paused: false }] });
    renderCockpit();
    await screen.findByRole("region", { name: "Resumo da IA" });
    fireEvent.click(screen.getByRole("button", { name: /^Mais$/ }));
    expect(await screen.findByRole("button", { name: /Devolver à Eva/ })).toBeDisabled();
  });
});

describe("VenderLeadV11Page", () => {
  const renderPage = (path: string) =>
    render(
      <MemoryRouter initialEntries={[path]}>
        <Routes>
          <Route path="/vender/:leadId" element={<VenderLeadV11Page />} />
        </Routes>
      </MemoryRouter>,
    );

  it("abre o lead pela rota, respeita ?aba= e registra o pin do atendimento", async () => {
    setup({
      crm_leads: [
        {
          id: MOCK_LEAD_ID,
          empresa_id: MOCK_EMPRESA_ID,
          pipeline_id: "pipe",
          conversation_id: CONVERSATION_ID,
          contact_name: "Ana Souza",
          contact_number: "(41) 99999-0000",
        },
      ],
      pipelines: [{ product_key: "MOBIPEDIDOS" }],
    });
    renderPage(`/vender/${MOCK_LEAD_ID}?aba=venda`);

    expect(await screen.findByTestId("proposal-panel")).toHaveTextContent(
      `${MOCK_LEAD_ID}|MOBIPEDIDOS`,
    );
    expect(screen.getByRole("heading", { name: "Ana Souza" })).toBeInTheDocument();
    const saved = JSON.parse(localStorage.getItem(OPEN_LEADS_STORAGE_KEY) ?? "{}") as {
      pins?: Array<{ leadId: string; productCode: string | null }>;
    };
    const pins = saved.pins ?? [];
    expect(pins[0]).toMatchObject({ leadId: MOCK_LEAD_ID, productCode: "MOBIPEDIDOS" });
  });

  it("lead fora da carteira mostra o estado vazio com o caminho de volta", async () => {
    setup({ crm_leads: [] });
    renderPage(`/vender/${MOCK_LEAD_ID}`);
    expect(await screen.findByText("Atendimento não encontrado")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: /Voltar para o Hoje/ })).toBeInTheDocument();
  });
});
