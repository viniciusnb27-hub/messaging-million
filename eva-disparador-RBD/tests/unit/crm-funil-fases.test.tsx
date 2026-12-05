import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import { CrmBoard, type BoardLead } from "@/components/crm/CrmBoard";
import { Funnel13Control } from "@/components/crm/Funnel13Control";
import { FunnelPanelView } from "@/components/crm/FunnelPanelView";
import { FunnelQuickFilters } from "@/components/crm/FunnelQuickFilters";
import { HumanQueue } from "@/components/crm/HumanQueue";
import { LeadFunnelPanel } from "@/components/crm/LeadFunnelPanel";
import type { Lead, Stage } from "@/components/crm/types";
import {
  applyQuickFilters,
  buildHumanQueue,
  EMPTY_QUICK_FILTERS,
  findBottlenecks,
  FUNNEL_RPC,
  groupStagesByPhase,
  effectiveLeadValue,
  isOverdue,
  normalizeChance,
  parsePanel,
  parseProfiles,
  phaseOfStage,
  type LeadProfile,
} from "@/lib/eva/funnel-phases";

// Funil inteligente (Trem 47 / F5a): as RPCs da F4 são simuladas; nada aqui chama o banco.
const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));
vi.mock("sonner", () => ({ toast: { success: vi.fn(), error: vi.fn() } }));

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
});

const stage = (id: string, key: string, name: string, position: number): Stage => ({
  id,
  pipeline_id: "p1",
  name,
  position,
  color: "blue",
  funnel_key: key,
  funnel_block: "VENDA",
  funnel_mode: "LIVRE",
});

const lead = (
  id: string,
  stageId: string,
  name: string,
  updated = "2026-10-28T10:00:00Z",
): Lead => ({
  id,
  empresa_id: "e1",
  pipeline_id: "p1",
  stage_id: stageId,
  conversation_id: null,
  contact_name: name,
  contact_number: "5511999990000",
  primary_email: null,
  lifecycle_status: "active",
  assigned_seller_id: null,
  lead_queue_id: null,
  claimed_from_queue_id: null,
  claimed_at: null,
  value: 149.9,
  notes: "",
  position: 0,
  created_at: "2026-10-28T10:00:00Z",
  updated_at: updated,
  erp_sync_status: "pending",
  erp_last_error: null,
});

const STAGES = [
  stage("s1", "NOVO_LEAD", "Novo lead", 0),
  stage("s2", "DEGUSTACAO", "Degustação", 1),
  stage("s3", "AGUARDANDO_PAGAMENTO", "Aguardando pagamento", 2),
  stage("s4", "CLIENTE_ATIVO", "Cliente ativo", 3),
  stage("s5", "PERDIDO", "Perdido", 4),
  stage("s6", "EM_ATRASO", "Em atraso", 5),
];

const profile = (patch: Partial<LeadProfile> & { leadId: string }): LeadProfile => ({
  temperature: null,
  intent: null,
  objection: null,
  nextAction: null,
  suggestedPlan: null,
  bestTime: null,
  humanAgent: null,
  valueCents: null,
  valueOrigin: null,
  withSeller: false,
  needsHuman: false,
  priority: 0,
  queueReason: null,
  stageSince: null,
  stageDeadlineHours: null,
  overdue: false,
  ...patch,
});

function wrap(ui: React.ReactElement) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={client}>{ui}</QueryClientProvider>);
}

describe("fases do funil", () => {
  it("agrupa as etapas nas 5 fases e põe Perdido na saída", () => {
    const groups = groupStagesByPhase(STAGES);
    expect(groups.map((group) => group.phase)).toEqual([
      "atrair",
      "experimentar",
      "converter",
      "cliente",
      "reter",
      "saida",
    ]);
    expect(groups[5].stages.map((item) => item.name)).toEqual(["Perdido"]);
    expect(groups.map((group) => group.phase)).toContain("reter");
  });

  it("prefere o campo de fase da F4 e cai para o bloco e para a chave", () => {
    expect(
      phaseOfStage({ funnel_key: "NOVO_LEAD", funnel_block: null, funnel_phase: "Reter" }),
    ).toBe("reter");
    expect(phaseOfStage({ funnel_key: null, funnel_block: "CONVERTER" })).toBe("converter");
    expect(phaseOfStage({ funnel_key: "EM_ATRASO", funnel_block: "CLIENTES" })).toBe("reter");
    expect(phaseOfStage({ funnel_key: "PERDIDO", funnel_block: null })).toBe("saida");
    expect(phaseOfStage({ funnel_key: "COM_VENDEDOR", funnel_block: null })).toBeNull();
    expect(phaseOfStage({ funnel_key: "OUTRA", funnel_block: null })).toBeNull();
  });

  it("etapa sem fase vai para 'Outras etapas'", () => {
    const groups = groupStagesByPhase([stage("x", "OUTRA", "Outra", 9)]);
    expect(groups).toHaveLength(1);
    expect(groups[0].phase).toBeNull();
  });
});

describe("perfil vivo, filtros e fila", () => {
  const raw = [
    {
      lead_id: "a",
      temperatura: "quente",
      objecao: "Achou caro",
      proxima_acao: "Mandar o link",
      precisa_humano: true,
      prioridade: 5,
      motivo_fila: "Pediu para falar com pessoa",
    },
    {
      lead_id: "b",
      temperatura: "fria",
      stage_since: "2026-10-20T00:00:00Z",
      prazo_horas: 24,
    },
    { lead_id: "c", temperatura: "morna", precisa_humano: true, prioridade: 2 },
    { temperatura: "quente" },
    null,
  ];

  it("lê as linhas da RPC e ignora as inválidas", () => {
    const map = parseProfiles(raw);
    expect([...map.keys()]).toEqual(["a", "b", "c"]);
    expect(map.get("a")?.needsHuman).toBe(true);
    expect(map.get("b")?.needsHuman).toBe(false);
    expect(parseProfiles(undefined).size).toBe(0);
  });

  it("calcula o prazo estourado pela data da etapa", () => {
    const map = parseProfiles(raw);
    const now = Date.parse("2026-10-29T00:00:00Z");
    expect(isOverdue(map.get("b"), now)).toBe(true);
    expect(isOverdue(map.get("a"), now)).toBe(false);
    expect(isOverdue(undefined, now)).toBe(false);
  });

  it("filtra por quentes, parados, objeção de preço e fase", () => {
    const leads = [lead("a", "s3", "A"), lead("b", "s1", "B"), lead("c", "s2", "C")];
    const profiles = parseProfiles(raw);
    const phaseByStage = new Map(STAGES.map((item) => [item.id, phaseOfStage(item)]));
    const run = (patch: Partial<typeof EMPTY_QUICK_FILTERS>) =>
      applyQuickFilters(
        leads,
        profiles,
        phaseByStage,
        { ...EMPTY_QUICK_FILTERS, ...patch },
        Date.parse("2026-10-29T00:00:00Z"),
      ).map((item) => item.id);
    expect(run({})).toEqual(["a", "b", "c"]);
    expect(run({ hotOnly: true })).toEqual(["a"]);
    expect(run({ overdueOnly: true })).toEqual(["b"]);
    expect(run({ priceObjection: true })).toEqual(["a"]);
    expect(run({ phase: "experimentar" })).toEqual(["c"]);
    expect(run({ hotOnly: true, phase: "atrair" })).toEqual([]);
  });

  it("ordena a fila humana por prioridade e depois por quem espera há mais tempo", () => {
    const leads = [
      lead("a", "s3", "A"),
      lead("b", "s1", "B"),
      lead("c", "s2", "C", "2026-10-27T00:00:00Z"),
      lead("d", "s2", "D", "2026-10-26T00:00:00Z"),
    ];
    const profiles = parseProfiles([...raw, { lead_id: "d", precisa_humano: true, prioridade: 2 }]);
    expect(buildHumanQueue(leads, profiles).map((item) => item.lead.id)).toEqual(["a", "d", "c"]);
  });
});

describe("kanban pelas fases", () => {
  function renderBoard(items: BoardLead[], phased: boolean) {
    const byStage = new Map<string, BoardLead[]>();
    for (const item of items)
      byStage.set(item.lead.stage_id, [...(byStage.get(item.lead.stage_id) ?? []), item]);
    render(
      <CrmBoard
        groups={phased ? groupStagesByPhase(STAGES) : [{ block: null, label: "", stages: STAGES }]}
        funnelMode={phased}
        itemsByStage={byStage}
        totals={new Map()}
        selectedIds={new Set()}
        recentMoves={new Set()}
        onToggleSelect={() => {}}
        onLeadClick={() => {}}
        onMove={() => {}}
        onDraggingChange={() => {}}
      />,
    );
  }

  it("mostra as 5 fases com a cor delas e o card enxuto", () => {
    renderBoard(
      [
        {
          lead: lead("a", "s3", "Maria"),
          responsible: "Eva",
          isEva: true,
          product: "",
          since: undefined,
          stageName: "Aguardando pagamento",
          profile: profile({
            leadId: "a",
            temperature: "quente",
            intent: "Quer contratar",
            objection: "Preço",
            nextAction: "Mandar o PIX",
            humanAgent: "Juliana",
          }),
        },
      ],
      true,
    );
    for (const key of ["atrair", "experimentar", "converter", "cliente", "reter", "saida"]) {
      expect(screen.getByTestId(`crm-fase-${key}`)).toBeTruthy();
    }
    const card = screen.getByTestId("crm-cartao");
    expect(within(card).getByText("Maria")).toBeTruthy();
    expect(within(card).getByTestId("crm-temperatura").getAttribute("data-temperatura")).toBe(
      "quente",
    );
    expect(within(card).getByTestId("crm-proxima-acao").textContent).toContain("Mandar o PIX");
    expect(within(card).getByTestId("crm-etiquetas").textContent).toContain("Preço");
    expect(within(card).getByTestId("crm-marca-humano").textContent).toContain("Juliana");
  });

  it("flag desligada: sem perfil o card fica como hoje", () => {
    renderBoard(
      [
        {
          lead: lead("a", "s1", "Maria"),
          responsible: "Eva",
          isEva: true,
          product: "",
          since: undefined,
        },
      ],
      false,
    );
    expect(screen.queryByTestId("crm-card-enxuto")).toBeNull();
    expect(screen.queryByTestId("crm-fase-atrair")).toBeNull();
    expect(screen.getByText("Maria")).toBeTruthy();
  });
});

describe("filtros rápidos e fila humana (tela)", () => {
  it("liga e limpa os filtros", () => {
    const onChange = vi.fn();
    const { rerender } = render(
      <FunnelQuickFilters value={EMPTY_QUICK_FILTERS} onChange={onChange} />,
    );
    fireEvent.click(screen.getByTestId("filtro-quentes"));
    expect(onChange).toHaveBeenLastCalledWith({ ...EMPTY_QUICK_FILTERS, hotOnly: true });
    fireEvent.click(screen.getByTestId("filtro-fase-converter"));
    expect(onChange).toHaveBeenLastCalledWith({ ...EMPTY_QUICK_FILTERS, phase: "converter" });
    expect(screen.queryByText("Limpar filtros")).toBeNull();
    rerender(
      <FunnelQuickFilters
        value={{ ...EMPTY_QUICK_FILTERS, priceObjection: true }}
        onChange={onChange}
      />,
    );
    fireEvent.click(screen.getByText("Limpar filtros"));
    expect(onChange).toHaveBeenLastCalledWith(EMPTY_QUICK_FILTERS);
  });

  it("lista a fila na ordem recebida e abre o lead", () => {
    const onOpen = vi.fn();
    const items = buildHumanQueue(
      [lead("a", "s3", "Ana"), lead("c", "s2", "Caio")],
      parseProfiles([
        { lead_id: "a", precisa_humano: true, prioridade: 9, motivo_fila: "Pediu atendente" },
        { lead_id: "c", precisa_humano: true, prioridade: 1 },
      ]),
    );
    render(<HumanQueue items={items} onOpen={onOpen} />);
    const rows = screen.getAllByTestId("crm-fila-item");
    expect(rows[0].textContent).toContain("Ana");
    expect(rows[0].textContent).toContain("Pediu atendente");
    fireEvent.click(within(rows[1]).getByText("Abrir"));
    expect(onOpen).toHaveBeenCalledWith("c");
  });

  it("fila vazia explica o que fazer", () => {
    render(<HumanQueue items={[]} onOpen={() => {}} />);
    expect(screen.getByText("Nada esperando por você")).toBeTruthy();
  });
});

describe("painel lateral do lead", () => {
  const renderPanel = (humanAgent: string | null = null) => {
    const onChanged = vi.fn();
    const onOpenFull = vi.fn();
    wrap(
      <LeadFunnelPanel
        lead={lead("a", "s3", "Maria")}
        stageName="Aguardando pagamento"
        phase="converter"
        profile={profile({
          leadId: "a",
          temperature: "morna",
          suggestedPlan: "Plano família",
          humanAgent,
          withSeller: humanAgent !== null,
        })}
        onClose={() => {}}
        onOpenFull={onOpenFull}
        onChanged={onChanged}
      />,
    );
    return { onChanged, onOpenFull };
  };

  it("mostra o perfil e o histórico do que a Eva fez e por quê", async () => {
    mocks.rpc.mockResolvedValue({
      data: [{ id: "h1", acao: "Mandou o PIX", motivo: "Cliente pediu o valor", em: null }],
      error: null,
    });
    renderPanel();
    expect(screen.getByText("Plano família")).toBeTruthy();
    expect(await screen.findByText("Mandou o PIX")).toBeTruthy();
    expect(screen.getByText(/Cliente pediu o valor/)).toBeTruthy();
    expect(mocks.rpc).toHaveBeenCalledWith(FUNNEL_RPC.history, { p_lead_id: "a" });
  });

  it("assumir atendimento chama a RPC e avisa a tela", async () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    const { onChanged } = renderPanel();
    fireEvent.click(screen.getByTestId("painel-assumir"));
    await waitFor(() => expect(onChanged).toHaveBeenCalled());
    expect(mocks.rpc).toHaveBeenCalledWith(FUNNEL_RPC.takeOver, { p_lead_id: "a" });
  });

  it("já em atendimento humano: o botão fica travado e mostra quem atende", () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    renderPanel("Juliana");
    expect((screen.getByTestId("painel-assumir") as HTMLButtonElement).disabled).toBe(true);
    expect(screen.getByTestId("painel-atendimento-humano").textContent).toContain("Juliana");
  });

  it("o link só sai depois da confirmação", async () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    const { onChanged } = renderPanel();
    fireEvent.click(screen.getByTestId("painel-link-pagamento"));
    expect(mocks.rpc).not.toHaveBeenCalledWith(FUNNEL_RPC.sendLink, expect.anything());
    fireEvent.click(await screen.findByText("Pedir envio"));
    await waitFor(() => expect(onChanged).toHaveBeenCalled());
    expect(mocks.rpc).toHaveBeenCalledWith(FUNNEL_RPC.sendLink, {
      p_lead_id: "a",
      p_kind: "pagamento",
    });
  });

  it("abre a ficha completa", () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    const { onOpenFull } = renderPanel();
    fireEvent.click(screen.getByText("Abrir ficha completa"));
    expect(onOpenFull).toHaveBeenCalled();
  });
});

describe("painel do funil (Diretoria)", () => {
  const RAW_PANEL = {
    stages: [
      {
        stage_id: "s1",
        name: "Novo lead",
        leads: 10,
        entraram: 20,
        avancaram: 10,
        tempo_parado_horas: 5,
        parados_alem_prazo: 0,
        value_cents: 100000,
        chance: 10,
      },
      {
        stage_id: "s3",
        name: "Aguardando pagamento",
        leads: 4,
        entraram: 8,
        avancaram: 2,
        tempo_parado_horas: 72,
        parados_alem_prazo: 3,
        value_cents: 60000,
        chance: 50,
      },
    ],
  };

  it("calcula a previsão por chance × valor quando o banco não manda", () => {
    const panel = parsePanel(RAW_PANEL);
    expect(panel.revenueForecastCents).toBe(10000 + 30000);
    expect(panel.forecastFromServer).toBe(false);
    expect(parsePanel({ ...RAW_PANEL, previsao_receita_cents: 123 }).revenueForecastCents).toBe(
      123,
    );
  });

  it("aponta o gargalo pela etapa com mais parados", () => {
    expect(findBottlenecks(parsePanel(RAW_PANEL).stages).map((item) => item.name)).toEqual([
      "Aguardando pagamento",
    ]);
  });

  it("mostra conversão, tempo parado, gargalo e previsão", async () => {
    mocks.rpc.mockResolvedValue({ data: RAW_PANEL, error: null });
    wrap(<FunnelPanelView empresaId="e1" />);
    const rows = await screen.findAllByTestId("painel-funil-linha");
    expect(rows).toHaveLength(2);
    expect(rows[0].textContent).toContain("50%");
    expect(rows[1].textContent).toContain("3 d");
    expect(rows[1].getAttribute("data-gargalo")).toBe("sim");
    expect(screen.getByText(/R\$\s*400,00/)).toBeTruthy();
  });

  it("erro da RPC mostra aviso com 'Tentar novamente'", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    wrap(<FunnelPanelView empresaId="e1" />);
    expect(await screen.findByText("Tentar novamente")).toBeTruthy();
    expect(screen.queryByText("boom")).toBeNull();
  });
});

describe("contrato da F4: marca Com vendedor e chance em percentual", () => {
  it("com_vendedor sem nome vira a marca 'Com vendedor' no card", () => {
    const map = parseProfiles([
      { lead_id: "a", com_vendedor: true, atendimento_humano: null },
      { lead_id: "b", atendimento_humano: "Juliana" },
      { lead_id: "c" },
    ]);
    expect(map.get("a")).toMatchObject({ withSeller: true, humanAgent: null });
    expect(map.get("b")).toMatchObject({ withSeller: true, humanAgent: "Juliana" });
    expect(map.get("c")?.withSeller).toBe(false);
    const item: BoardLead = {
      lead: lead("a", "s1", "Maria"),
      responsible: "Eva",
      isEva: true,
      product: "",
      since: undefined,
      profile: map.get("a"),
    };
    render(
      <CrmBoard
        groups={[{ block: null, label: "", stages: STAGES }]}
        funnelMode={false}
        itemsByStage={new Map([["s1", [item]]])}
        totals={new Map()}
        selectedIds={new Set()}
        recentMoves={new Set()}
        onToggleSelect={() => {}}
        onLeadClick={() => {}}
        onMove={() => {}}
        onDraggingChange={() => {}}
      />,
    );
    expect(screen.getByTestId("crm-marca-humano").textContent).toBe("Com vendedor");
  });

  it("COM_VENDEDOR não é fase nem coluna; a chance vem de 0 a 100", () => {
    expect(phaseOfStage({ funnel_key: "COM_VENDEDOR", funnel_block: null })).toBeNull();
    const panel = parsePanel({
      stages: [{ stage_id: "s", name: "X", chance: 150, value_cents: 1000, leads: 1 }],
    });
    expect(panel.stages[0].chance).toBe(1);
    expect(normalizeChance(35)).toBe(0.35);
    expect(normalizeChance(0.4)).toBe(0.4);
    expect(normalizeChance(null)).toBeNull();
  });
});

describe("valor do card (forward-fix)", () => {
  it("lê valor_cents e a origem do perfil", () => {
    const map = parseProfiles([
      { lead_id: "a", valor_cents: 14990, valor_origem: "contrato" },
      { lead_id: "b", valor_cents: null, valor_origem: "estranha" },
    ]);
    expect(map.get("a")).toMatchObject({ valueCents: 14990, valueOrigin: "contrato" });
    expect(map.get("b")).toMatchObject({ valueCents: null, valueOrigin: null });
  });

  it("usa o valor do lead; sem ele, o do banco; sem nenhum, fica sem valor", () => {
    const withValue = profile({ leadId: "a", valueCents: 9990 });
    expect(effectiveLeadValue({ value: 50 }, withValue)).toBe(50);
    expect(effectiveLeadValue({ value: null }, withValue)).toBe(99.9);
    expect(effectiveLeadValue({ value: 0 }, withValue)).toBe(99.9);
    expect(effectiveLeadValue({ value: null }, profile({ leadId: "b" }))).toBeNull();
    expect(effectiveLeadValue({ value: null }, undefined)).toBeNull();
  });
});

describe("botão do funil de 13 etapas (Diretoria)", () => {
  const renderControl = (data: Record<string, unknown>) => {
    mocks.rpc.mockImplementation((name: string) =>
      Promise.resolve({ data: name === "eva_funnel13_status" ? data : {}, error: null }),
    );
    const onChanged = vi.fn();
    wrap(<Funnel13Control empresaId="e1" pipelineId="p1" onChanged={onChanged} />);
    return onChanged;
  };

  it("aplicado: mostra a data e desfaz só depois da confirmação", async () => {
    const onChanged = renderControl({
      applied: true,
      appliedAt: "2026-10-29T15:00:00Z",
      flagOn: true,
    });
    expect((await screen.findByTestId("crm-funil13")).textContent).toContain("aplicado em 29/10");
    fireEvent.click(screen.getByTestId("crm-funil13-botao"));
    expect(mocks.rpc).not.toHaveBeenCalledWith("eva_funnel13_revert", expect.anything());
    const dialog = await screen.findByRole("alertdialog");
    fireEvent.click(within(dialog).getByRole("button", { name: "Desfazer" }));
    await waitFor(() => expect(onChanged).toHaveBeenCalled());
    expect(mocks.rpc).toHaveBeenCalledWith("eva_funnel13_revert", {
      p_empresa_id: "e1",
      p_pipeline_id: "p1",
    });
  });

  it("não aplicado: oferece Aplicar", async () => {
    renderControl({ applied: false, appliedAt: null, flagOn: true });
    expect((await screen.findByTestId("crm-funil13-botao")).textContent).toBe("Aplicar");
  });

  it("sem permissão a leitura falha e o botão some", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: { message: "42501" } });
    wrap(<Funnel13Control empresaId="e1" pipelineId="p1" onChanged={() => {}} />);
    await waitFor(() => expect(mocks.rpc).toHaveBeenCalled());
    expect(screen.queryByTestId("crm-funil13")).toBeNull();
  });
});
