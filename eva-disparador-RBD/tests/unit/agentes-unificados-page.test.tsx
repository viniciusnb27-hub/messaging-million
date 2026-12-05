import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { AgentesUnificados } from "@/components/eva/fluxos/AgentesUnificados";

const FIRST_TEXT = ["lead_no_reply", "1"].join(".");

const mocks = vi.hoisted(() => ({
  save: vi.fn(async () => undefined),
  restore: vi.fn(async () => undefined),
  detail: null as unknown,
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ isLoading: false, data: { empresaId: "empresa-1" } }),
}));
vi.mock("@/integrations/supabase/client", () => {
  const rows = [
    {
      id: "a1",
      name: "Sofia",
      type: "receptive",
      status: "active",
      agent_config: { product_service_description: "Atende pacientes da MobiMedical" },
      agent_devices: [{ lifecycle: "active" }],
    },
    {
      id: "a2",
      name: "Miguel",
      type: "receptive",
      status: "inactive",
      agent_config: null,
      agent_devices: [],
    },
  ];
  const builder = { select: () => builder, order: async () => ({ data: rows, error: null }) };
  return { supabase: { from: () => builder, rpc: vi.fn() } };
});
vi.mock("@/lib/eva/agentes-unificados", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/agentes-unificados")>();
  return {
    ...actual,
    fetchOverview: vi.fn(async () =>
      actual.parseOverview({
        voice_flag: false,
        robots: [
          { key: "followup", enabled: false, conversations_today: 4 },
          { key: "cobranca", enabled: true, conversations_today: 2 },
          { key: "pos_consulta", enabled: false },
          { key: "conciliacao", enabled: false },
          { key: "humano_b2b", enabled: null },
        ],
        agents: [{ id: "a1", conversations_today: 7, sales_today: 2, ai_cost_cents_today: 150 }],
      }),
    ),
    fetchSupervisorSummary: vi.fn(async () =>
      actual.parseSupervisorSummary({
        ligado: true,
        checagens_hoje: 24,
        problemas_abertos: 3,
        corrigidos: 2,
      }),
    ),
    fetchRobot: vi.fn(async () => actual.parseRobotDetail(mocks.detail)),
    saveRobot: (...args: unknown[]) => (mocks.save as (...a: unknown[]) => unknown)(...args),
    restoreRobot: (...args: unknown[]) => (mocks.restore as (...a: unknown[]) => unknown)(...args),
  };
});

const followupDetail = () => ({
  robot: "followup",
  enabled: false,
  texts: [
    { key: FIRST_TEXT, body: "Oi{{nome}}! Ficou alguma dúvida?", custom: false },
    { key: "payment_abandoned.1", body: "Seu link: {{link}}", custom: true },
  ],
  settings: { business_start: "09:00", business_end: "19:00", max_per_chip_day: 30 },
  runtime: {},
  versions: [
    { version: 2, note: "ajuste", created_at: "2026-10-28T12:00:00Z" },
    { version: 1, note: "Texto original", created_at: "2026-10-27T12:00:00Z" },
  ],
});

function renderAt(url: string) {
  const client = new QueryClient();
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter initialEntries={[url]}>
        <AgentesUnificados />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.save.mockClear();
  mocks.restore.mockClear();
});

describe("AgentesUnificados", () => {
  it("mostra um cartão por agente real e por robô, sem o agente aposentado", async () => {
    renderAt("/fluxos?aba=agentes");
    await waitFor(() => expect(screen.getAllByTestId("agente-unificado-card")).toHaveLength(7));
    expect(screen.getByRole("heading", { name: "Sofia" })).toBeTruthy();
    expect(screen.queryByText("Miguel")).toBeNull();
    for (const nome of [
      "Follow-up",
      "Cobrança (régua)",
      "Pós-consulta",
      "Conciliação",
      "Humano B2B",
      "Supervisor",
    ]) {
      expect(screen.getByText(nome)).toBeTruthy();
    }
    expect(screen.getAllByText("Sempre ativo")).toHaveLength(1);
    expect(screen.getAllByText("Ligado").length).toBeGreaterThanOrEqual(2);
    expect(screen.getByText("24")).toBeTruthy();
    expect(screen.getByText("7")).toBeTruthy();
  });

  it("abre o robô com o texto atual já preenchido e salva com a nota", async () => {
    mocks.detail = followupDetail();
    renderAt("/fluxos?aba=agentes&agente=followup");
    const box = (await screen.findByLabelText(/Lead sem resposta, passo 1/)) as HTMLTextAreaElement;
    expect(box.value).toBe("Oi{{nome}}! Ficou alguma dúvida?");
    expect(screen.getByText("editado")).toBeTruthy();
    expect((screen.getByLabelText("Começa às") as HTMLInputElement).value).toBe("09:00");
    fireEvent.change(box, { target: { value: "Oi{{nome}}! Posso ajudar?" } });
    fireEvent.change(screen.getByLabelText(/O que mudou/), { target: { value: "mais curto" } });
    fireEvent.click(screen.getByRole("button", { name: /Salvar/ }));
    await waitFor(() => expect(mocks.save).toHaveBeenCalledTimes(1));
    const call = mocks.save.mock.calls[0] as unknown as [
      string,
      string,
      { texts: Record<string, string>; note: string },
    ];
    expect(call[1]).toBe("followup");
    expect(call[2].texts["lead_no_reply.1"]).toBe("Oi{{nome}}! Posso ajudar?");
    expect(call[2].note).toBe("mais curto");
  });

  it("recusa variável desconhecida antes de chamar o banco", async () => {
    mocks.detail = followupDetail();
    renderAt("/fluxos?aba=agentes&agente=followup");
    const box = await screen.findByLabelText(/Lead sem resposta, passo 1/);
    fireEvent.change(box, { target: { value: "Oi {{name}}!" } });
    expect(screen.getByText(/Variável desconhecida/)).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: /Salvar/ }));
    await new Promise((r) => setTimeout(r, 20));
    expect(mocks.save).not.toHaveBeenCalled();
  });

  it("volta para a versão anterior em dois toques e trava a voz sem a chave", async () => {
    mocks.detail = followupDetail();
    renderAt("/fluxos?aba=agentes&agente=followup");
    await screen.findByTestId("versoes");
    expect(screen.getByLabelText("Responder também em voz")).toHaveProperty("disabled", true);
    fireEvent.click(screen.getByRole("button", { name: "Voltar para esta" }));
    expect(mocks.restore).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "Confirmar" }));
    await waitFor(() => expect(mocks.restore).toHaveBeenCalledWith("empresa-1", "followup", 1));
  });

  it("mostra o resumo do Supervisor", async () => {
    mocks.detail = {
      robot: "supervisor",
      enabled: null,
      texts: [],
      settings: {},
      runtime: {},
      versions: [],
    };
    renderAt("/fluxos?aba=agentes&agente=supervisor");
    const box = await screen.findByTestId("supervisor-resumo");
    expect(box.textContent).toContain("24");
    expect(box.textContent).toContain("Problemas abertos");
    expect(screen.getByLabelText("Modelo de IA")).toBeTruthy();
  });
});
