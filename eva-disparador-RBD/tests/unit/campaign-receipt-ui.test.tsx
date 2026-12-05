import { act, cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const state = vi.hoisted(() => ({
  routeId: "campaign-a",
  navigate: vi.fn(),
  campaign: {
    id: "campaign-a",
    name: "Campanha A",
    status: "completed",
    total_contacts: 2,
    agents: { name: "Agente" },
  },
  contacts: [
    { id: "contact-a", name: "Ana", phone: "5511999999999", status: "sent", attempt_count: 1 },
    { id: "contact-b", name: "Bia", phone: "5511988888888", status: "sent", attempt_count: 1 },
  ] as Array<Record<string, unknown>>,
  contactsError: null as { message: string } | null,
  deferred: [] as Array<{ resolve: (value: unknown) => void; reject: (error: unknown) => void }>,
}));
const { rpc, removeChannel } = vi.hoisted(() => ({ rpc: vi.fn(), removeChannel: vi.fn() }));

function deferredRpc() {
  return new Promise((resolve, reject) => state.deferred.push({ resolve, reject }));
}

vi.mock("react-router-dom", () => ({
  useParams: () => ({ id: state.routeId }),
  useNavigate: () => state.navigate,
}));
vi.mock("@/components/ui/button", () => ({
  Button: ({ children, ...props }: any) => <button {...props}>{children}</button>,
}));
vi.mock("@/components/ui/card", () => ({
  Card: ({ children }: any) => <section>{children}</section>,
  CardContent: ({ children }: any) => <div>{children}</div>,
  CardHeader: ({ children }: any) => <header>{children}</header>,
  CardTitle: ({ children }: any) => <h2>{children}</h2>,
}));
vi.mock("@/components/ui/progress", () => ({ Progress: () => <div /> }));
vi.mock("@/components/ui/table", () => ({
  Table: ({ children }: any) => <table>{children}</table>,
  TableBody: ({ children }: any) => <tbody>{children}</tbody>,
  TableCell: ({ children, ...props }: any) => <td {...props}>{children}</td>,
  TableHead: ({ children, ...props }: any) => <th {...props}>{children}</th>,
  TableHeader: ({ children }: any) => <thead>{children}</thead>,
  TableRow: ({ children }: any) => <tr>{children}</tr>,
}));
vi.mock("@/components/eva", () => ({
  GlassCard: ({ children }: any) => <section>{children}</section>,
  MetricCard: ({ label, value }: any) => (
    <div>
      {label}:{String(value)}
    </div>
  ),
  PageHeader: ({ title, actions }: any) => (
    <header>
      <h1>{title}</h1>
      {actions}
    </header>
  ),
}));
// Os painéis de aprovação e de envio ao vivo têm testes próprios.
vi.mock("@/components/eva/CampaignLaunchPanel", () => ({ CampaignLaunchPanel: () => null }));
vi.mock("@/components/eva/CampaignLivePanel", () => ({ CampaignLivePanel: () => null }));
vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({ invalidateQueries: vi.fn() }),
}));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));
vi.mock("lucide-react", () => ({
  Play: () => <svg />,
  Pause: () => <svg />,
  StopCircle: () => <svg />,
  Download: () => <svg />,
  ArrowLeft: () => <svg />,
  CheckCircle2: () => <svg />,
  RotateCcw: () => <svg />,
  XCircle: () => <svg />,
  ShieldAlert: () => <svg />,
  Users: () => <svg />,
}));
vi.mock("../../src/integrations/supabase/client", () => {
  const channel = { on: () => channel, subscribe: () => channel };
  const query = (table: string) => ({
    select: () => ({
      eq: () =>
        table === "blast_campaigns"
          ? { single: async () => ({ data: state.campaign, error: null }) }
          : {
              order: () => ({
                order: () => ({
                  range: async () => ({ data: state.contacts, error: state.contactsError }),
                }),
              }),
            },
      in: async () => ({ data: [], error: null }),
    }),
  });
  return {
    supabase: {
      rpc,
      from: query,
      channel: () => channel,
      removeChannel,
      functions: { invoke: vi.fn() },
    },
  };
});

import { readCampaignReceipts } from "../../src/lib/blasts/campaign-receipts";
import BlastDetailPage from "../../src/pages/BlastDetailPage";

const valid = {
  contacts: [
    {
      contact_id: "contact-1",
      receipt_key: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      delivered_observed_at: null,
      read_observed_at: "2026-09-12T13:00:00Z",
    },
  ],
  attempts: [],
  unique_delivered_messages: 1,
  unique_read_messages: 1,
  observed_at: "2026-09-12T13:01:00Z",
};

describe("campaign receipt read model", () => {
  beforeEach(() => rpc.mockReset());

  it("does not request an empty contact list", async () => {
    await expect(readCampaignReceipts("campaign-1", [])).resolves.toBeNull();
    expect(rpc).not.toHaveBeenCalled();
  });

  it("rejects more than 1000 displayed contacts", async () => {
    await expect(
      readCampaignReceipts(
        "campaign-1",
        Array.from({ length: 1001 }, (_, i) => `c-${i}`),
      ),
    ).rejects.toThrow("campaign_receipts_contact_limit");
    expect(rpc).not.toHaveBeenCalled();
  });

  it("keeps provider error as unavailable instead of zero", async () => {
    rpc.mockResolvedValue({ data: null, error: { message: "permission denied" } });
    await expect(readCampaignReceipts("campaign-1", ["contact-1"])).rejects.toThrow(
      "permission denied",
    );
  });

  it("accepts read observed before delivery and preserves distinct stats", async () => {
    rpc.mockResolvedValue({
      data: { ...valid, contacts: [valid.contacts[0], valid.contacts[0]] },
      error: null,
    });
    const result = await readCampaignReceipts("campaign-1", ["contact-1"]);
    expect(result?.contacts).toHaveLength(2);
    expect(result?.contacts[0].delivered_observed_at).toBeNull();
    expect(result?.unique_delivered_messages).toBe(1);
    expect(result?.unique_read_messages).toBe(1);
  });

  it("rejects malformed ids and arrays rather than coercing arbitrary values", async () => {
    rpc.mockResolvedValue({
      data: { ...valid, contacts: [{ ...valid.contacts[0], contact_id: 42 }] },
      error: null,
    });
    await expect(readCampaignReceipts("campaign-1", ["contact-1"])).rejects.toThrow(
      "campaign_receipts_invalid_response",
    );
  });
});

describe("campaign receipt UI", () => {
  beforeEach(() => {
    rpc.mockReset();
    removeChannel.mockReset();
    state.routeId = "campaign-a";
    state.campaign = {
      id: "campaign-a",
      name: "Campanha A",
      status: "completed",
      total_contacts: 2,
      agents: { name: "Agente" },
    };
    state.contacts = [
      { id: "contact-a", name: "Ana", phone: "5511999999999", status: "sent", attempt_count: 1 },
      { id: "contact-b", name: "Bia", phone: "5511988888888", status: "sent", attempt_count: 1 },
    ];
    state.contactsError = null;
    state.deferred.length = 0;
  });
  afterEach(() => {
    cleanup();
    vi.useRealTimers();
  });

  const view = async () => {
    render(<BlastDetailPage />);
    await waitFor(() => expect(rpc).toHaveBeenCalledTimes(1));
  };
  const resolveReceipt = (index: number, model = valid) =>
    state.deferred[index].resolve({ data: model, error: null });

  it("keeps loading distinct from no observed receipt", async () => {
    rpc.mockImplementation(deferredRpc);
    await view();
    expect(screen.getByText("Carregando comprovantes…")).toBeInTheDocument();
    expect(screen.queryByText("Sem comprovante observado")).not.toBeInTheDocument();
  });

  it("shows N-D instead of zero when the receipt RPC fails", async () => {
    rpc.mockImplementation(deferredRpc);
    await view();
    await act(async () =>
      state.deferred[0].resolve({ data: null, error: { message: "permission denied" } }),
    );
    expect(await screen.findByText(/Comprovantes indisponíveis no momento/)).toBeInTheDocument();
    expect(screen.queryByText(/Entrega observada: 0 mensagens distintas/)).not.toBeInTheDocument();
  });

  it("ignores an old route response and queues exactly one read for the latest same-length ids", async () => {
    rpc.mockImplementation(deferredRpc);
    const page = render(<BlastDetailPage />);
    await waitFor(() => expect(rpc).toHaveBeenCalledTimes(1));
    state.routeId = "campaign-b";
    state.campaign = { ...state.campaign, id: "campaign-b", name: "Campanha B" };
    state.contacts = [
      { id: "contact-c", name: "Caio", phone: "5511977777777", status: "sent", attempt_count: 1 },
      { id: "contact-d", name: "Dani", phone: "5511966666666", status: "sent", attempt_count: 1 },
    ];
    page.rerender(<BlastDetailPage />);
    await act(async () => resolveReceipt(0));
    await waitFor(() => expect(rpc).toHaveBeenCalledTimes(2));
    expect(rpc.mock.calls[1][1]).toEqual({
      p_campaign_id: "campaign-b",
      p_contact_ids: ["contact-c", "contact-d"],
    });
    expect(screen.queryByText(/Leitura observada em/)).not.toBeInTheDocument();
    await act(async () =>
      resolveReceipt(1, {
        ...valid,
        contacts: [{ ...valid.contacts[0], contact_id: "contact-c" }],
      }),
    );
    expect(await screen.findByText(/Leitura observada em/)).toBeInTheDocument();
  });

  it("does not overlap interval reads and clears the interval on unmount", async () => {
    vi.useFakeTimers();
    rpc.mockImplementation(deferredRpc);
    const page = render(<BlastDetailPage />);
    await act(async () => {});
    expect(rpc).toHaveBeenCalledTimes(1);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(45_000);
    });
    expect(rpc).toHaveBeenCalledTimes(1);
    page.unmount();
    await act(async () => {
      await vi.advanceTimersByTimeAsync(45_000);
    });
    expect(rpc).toHaveBeenCalledTimes(1);
  });

  it("renders distinct receipt metrics even when two contacts share a receipt observation", async () => {
    rpc.mockResolvedValue({
      data: {
        ...valid,
        contacts: [valid.contacts[0], { ...valid.contacts[0], contact_id: "contact-b" }],
      },
      error: null,
    });
    render(<BlastDetailPage />);
    expect(await screen.findByText(/Entrega observada: 1 mensagens distintas/)).toBeInTheDocument();
  });

  it("clears the previous campaign receipt summary when the next campaign has no contacts", async () => {
    rpc.mockResolvedValue({ data: valid, error: null });
    const page = render(<BlastDetailPage />);
    expect(await screen.findByText(/Entrega observada: 1 mensagens distintas/)).toBeInTheDocument();

    state.routeId = "campaign-b";
    state.campaign = { ...state.campaign, id: "campaign-b", name: "Campanha B", total_contacts: 0 };
    state.contacts = [];
    page.rerender(<BlastDetailPage />);

    expect(await screen.findByText("Não consultado")).toBeInTheDocument();
    expect(screen.queryByText(/Entrega observada: 1 mensagens distintas/)).not.toBeInTheDocument();
    expect(rpc).toHaveBeenCalledTimes(1);
  });

  it("clears the previous campaign receipt summary when the next contacts query fails", async () => {
    rpc.mockResolvedValue({ data: valid, error: null });
    const page = render(<BlastDetailPage />);
    expect(await screen.findByText(/Entrega observada: 1 mensagens distintas/)).toBeInTheDocument();

    state.routeId = "campaign-b";
    state.campaign = { ...state.campaign, id: "campaign-b", name: "Campanha B" };
    state.contacts = [];
    state.contactsError = { message: "contacts unavailable" };
    page.rerender(<BlastDetailPage />);

    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível carregar os contatos",
    );
    expect(screen.getByText("Não consultado")).toBeInTheDocument();
    expect(screen.queryByText(/Entrega observada: 1 mensagens distintas/)).not.toBeInTheDocument();
    expect(rpc).toHaveBeenCalledTimes(1);
  });
});
