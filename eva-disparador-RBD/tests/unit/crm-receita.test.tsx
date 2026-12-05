import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { cleanup, render, screen, within } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { CrmChangesFeed } from "@/components/crm/CrmChangesFeed";
import { CrmLeadList, type CrmListRow } from "@/components/crm/CrmLeadList";
import { CrmRevenueStrip } from "@/components/crm/CrmRevenueStrip";
import type { Lead, Stage } from "@/components/crm/types";
import { DIRETORIA_CANCEL_UNAVAILABLE, runDiretoriaCancel } from "@/lib/eva/funil-mobimedical";
import type { LeadAttribution } from "@/lib/eva/lead-ownership";
import {
  conversionByStage,
  displayStageName,
  formatDays,
  matchesPeriod,
  overallConversion,
  parseFunnelSummary,
  productLabel,
  responsibleLabel,
  simpleChannel,
  simpleOwner,
  stageTotals,
  timeInStage,
} from "@/lib/eva/crm-receita";

// CRM com a receita e o funil ao vivo (pedidos 32 e 33 do dono, 26/10).

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
});

const read = (file: string) => readFileSync(resolve(process.cwd(), file), "utf8");

const RAW = {
  escopo: "EMPRESA",
  funil: true,
  etapas: [
    { stage_id: "s1", funnel_key: "NOVO_LEAD", funnel_block: "VENDA", leads: 2, valor: 150 },
  ],
  em_negociacao: { leads: 2, valor: 150 },
  coorte: 10,
  alcancaram: { EM_CONTATO: 10, QUALIFICADO: 6, PROPOSTA: 4, CLIENTE_ATIVO: 2 },
  dias_ate_venda: 6.5,
  amostra_venda: 2,
  desde: { "lead-1": "2026-10-20T10:00:00Z" },
  hoje: {
    total: 1,
    itens: [
      {
        lead_id: "lead-1",
        nome: "Contato sintético",
        em: "2026-10-26T10:00:00Z",
        de: "Qualificacao",
        para: "Proposta enviada",
        quem: "Eva",
      },
    ],
  },
};

const stage = (over: Partial<Stage>): Stage => ({
  id: "st",
  pipeline_id: "p",
  name: "Novo lead",
  position: 0,
  color: "slate",
  funnel_key: "NOVO_LEAD",
  funnel_block: "VENDA",
  funnel_mode: "LIVRE",
  ...over,
});

const lead = (over: Partial<Lead> = {}): Lead => ({
  id: "lead-1",
  empresa_id: "e",
  pipeline_id: "p",
  stage_id: "st",
  conversation_id: null,
  contact_name: "Contato sintético",
  contact_number: null,
  primary_email: null,
  lifecycle_status: "active",
  assigned_seller_id: null,
  lead_queue_id: null,
  claimed_from_queue_id: null,
  claimed_at: null,
  value: 100,
  notes: "",
  position: 0,
  created_at: "2026-10-01T00:00:00Z",
  updated_at: "2026-10-01T00:00:00Z",
  erp_sync_status: "not_sent",
  erp_last_error: null,
  ...over,
});

const attribution = (over: Partial<LeadAttribution> = {}): LeadAttribution => ({
  channel: "IMPORTACAO_LSX",
  utm_source: null,
  utm_medium: null,
  utm_campaign: "IMPORTACAO_LSX",
  utm_content: null,
  utm_term: null,
  campaign_id: null,
  owner_kind: "EVA_INTERNO",
  owner_id: null,
  owner: "EVA_INTERNO",
  owner_label: null,
  generates_commission: false,
  commission_beneficiary: null,
  commission_rule: "SEM_COMISSAO",
  cost_center_code: "X",
  cost_center_id: null,
  cost_center_name: null,
  ...over,
});

describe("números do funil", () => {
  it("lê a resposta da função sem inventar valores", () => {
    const summary = parseFunnelSummary(RAW);
    expect(summary.scope).toBe("EMPRESA");
    expect(summary.isFunnel).toBe(true);
    expect(summary.negotiation).toEqual({ leads: 2, value: 150 });
    expect(summary.daysToSale).toBe(6.5);
    expect(summary.since.get("lead-1")).toBe("2026-10-20T10:00:00Z");
    expect(summary.today.items[0].quem).toBe("Eva");
    const empty = parseFunnelSummary(null);
    expect(empty.negotiation).toEqual({ leads: 0, value: 0 });
    expect(empty.daysToSale).toBeNull();
    expect(empty.today.items).toEqual([]);
  });

  it("calcula a conversão sobre os leads trabalhados", () => {
    const summary = parseFunnelSummary(RAW);
    expect(overallConversion(summary)).toBe(20);
    const steps = conversionByStage(summary);
    expect(steps.find((step) => step.key === "QUALIFICADO")?.percent).toBe(60);
    expect(steps.find((step) => step.key === "CLIENTE_ATIVO")?.percent).toBe(20);
    expect(overallConversion({ cohort: 0, reached: {} })).toBeNull();
    expect(conversionByStage({ cohort: 0, reached: {} })).toEqual([]);
  });

  it("soma quantidade e valor por etapa", () => {
    const totals = stageTotals([
      { stage_id: "a", value: 100 },
      { stage_id: "a", value: null },
      { stage_id: "b", value: 50 },
    ]);
    expect(totals.get("a")).toEqual({ count: 2, value: 100 });
    expect(totals.get("b")).toEqual({ count: 1, value: 50 });
  });
});

describe("textos simples", () => {
  it("diz há quanto tempo o lead está na etapa", () => {
    const now = Date.parse("2026-10-26T12:00:00Z");
    expect(timeInStage("2026-10-26T11:59:40Z", now)).toBe("agora");
    expect(timeInStage("2026-10-26T11:30:00Z", now)).toBe("30 min");
    expect(timeInStage("2026-10-26T09:00:00Z", now)).toBe("3 h");
    expect(timeInStage("2026-10-25T09:00:00Z", now)).toBe("1 dia");
    expect(timeInStage("2026-10-21T09:00:00Z", now)).toBe("5 dias");
    expect(timeInStage(undefined, now)).toBe("");
    expect(formatDays(null)).toBe("—");
    expect(formatDays(0.4)).toBe("menos de 1 dia");
    expect(formatDays(6.5)).toBe("6,5 dias");
  });

  it("sem vendedor o responsável é a Eva, nunca Não atribuído", () => {
    const sellers = new Map([["v1", { name: "Ana Souza", email: "a@x.test" }]]);
    expect(responsibleLabel({ assigned_seller_id: null }, sellers)).toBe("Eva");
    expect(responsibleLabel({ assigned_seller_id: "v1" }, sellers)).toBe("Ana Souza");
    expect(responsibleLabel({ assigned_seller_id: "v2" }, sellers)).toBe("Vendedor");
  });

  it("troca código técnico por texto simples", () => {
    expect(simpleChannel(attribution())).toBe("Importação LSX");
    expect(simpleChannel(attribution({ channel: "SITE", utm_campaign: "OUTUBRO_VERDE" }))).toBe(
      "Site · Outubro verde",
    );
    expect(simpleOwner(attribution())).toEqual({ title: "Direto", detail: "" });
    expect(
      simpleOwner(
        attribution({
          owner_kind: "REVENDA",
          owner_label: "Clínica Sul",
          generates_commission: true,
        }),
      ),
    ).toEqual({ title: "Revenda: Clínica Sul", detail: "Gera comissão" });
    expect(simpleChannel(null)).toBe("—");
  });

  it("coloca acento nas etapas antigas e tira o nome da empresa do produto", () => {
    expect(displayStageName("Qualificacao")).toBe("Qualificação");
    expect(displayStageName("Proposta enviada")).toBe("Proposta enviada");
    expect(productLabel({ name: "Comercial MobiMedical" })).toBe("MobiMedical");
    expect(productLabel(undefined)).toBe("");
  });

  it("filtra por período de entrada", () => {
    const now = new Date("2026-10-26T12:00:00");
    expect(matchesPeriod("2026-10-26T08:00:00", "today", now)).toBe(true);
    expect(matchesPeriod("2026-10-25T08:00:00", "today", now)).toBe(false);
    expect(matchesPeriod("2026-10-20T08:00:00", "7d", now)).toBe(true);
    expect(matchesPeriod("2026-09-30T08:00:00", "month", now)).toBe(false);
    expect(matchesPeriod("2020-01-01T00:00:00", "all", now)).toBe(true);
  });
});

describe("topo com a receita", () => {
  it("mostra os quatro números e a conversão por etapa", () => {
    render(
      <CrmRevenueStrip
        summary={parseFunnelSummary(RAW)}
        loading={false}
        monthSales={{ cents: 1234500, count: 3 }}
      />,
    );
    expect(screen.getByTestId("crm-kpi-negociacao")).toHaveTextContent("R$ 150,00");
    expect(screen.getByTestId("crm-kpi-ganho")).toHaveTextContent("R$ 12.345,00");
    expect(screen.getByTestId("crm-kpi-ganho")).toHaveTextContent("3 vendas pagas");
    expect(screen.getByTestId("crm-kpi-conversao")).toHaveTextContent("20%");
    expect(screen.getByTestId("crm-kpi-tempo")).toHaveTextContent("6,5 dias");
    expect(screen.getByTestId("crm-conversao-etapas")).toHaveTextContent("Qualificado 60%");
  });

  it("sem acesso ao Cockpit não inventa o ganho do mês", () => {
    render(
      <CrmRevenueStrip
        summary={parseFunnelSummary({ ...RAW, escopo: "CARTEIRA" })}
        loading={false}
        monthSales={null}
      />,
    );
    expect(screen.queryByTestId("crm-kpi-ganho")).toBeNull();
    expect(screen.getByTestId("crm-kpi-negociacao")).toHaveTextContent("minha carteira");
  });

  it("o feed mostra o que mudou hoje, com acento e a Eva como autora", () => {
    const summary = parseFunnelSummary(RAW);
    render(<CrmChangesFeed total={summary.today.total} items={summary.today.items} />);
    const feed = screen.getByTestId("crm-mudou-hoje");
    expect(feed).toHaveTextContent("Qualificação");
    expect(feed).toHaveTextContent("Proposta enviada");
    expect(feed).toHaveTextContent("Eva");
    cleanup();
    render(<CrmChangesFeed total={0} items={[]} />);
    expect(screen.getByTestId("crm-mudou-hoje")).toHaveTextContent("Nada ainda");
  });
});

describe("lista", () => {
  const rows: CrmListRow[] = [
    {
      lead: lead(),
      stage: stage({ id: "st" }),
      statusLabel: "Novo lead",
      responsible: "Eva",
      isEva: true,
      product: "MobiMedical",
      since: undefined,
      attribution: attribution(),
    },
  ];
  const props = {
    stages: [stage({ id: "st" })],
    selectedIds: new Set<string>(),
    onToggleSelect: vi.fn(),
    onToggleAll: vi.fn(),
    onLeadClick: vi.fn(),
    onChangeStage: vi.fn(),
  };

  it("tem UM status por linha, sem o selo Ativo, e texto simples nas colunas", () => {
    render(<CrmLeadList {...props} rows={rows} />);
    const table = screen.getByTestId("crm-lista").querySelector("table") as HTMLElement;
    const line = within(table).getByTestId("crm-linha");
    expect(within(line).getAllByTestId("crm-status-selo")).toHaveLength(1);
    expect(line).not.toHaveTextContent(/\bAtivo\b/);
    expect(line).not.toHaveTextContent("Não atribuído");
    expect(line).not.toHaveTextContent("IMPORTACAO_LSX");
    expect(line).toHaveTextContent("Importação LSX");
    expect(line).toHaveTextContent("Direto");
    expect(line).toHaveTextContent("Eva");
  });

  it("sem leads mostra o estado vazio", () => {
    render(<CrmLeadList {...props} rows={[]} />);
    expect(screen.getByText(/Nenhum contato nesta visão/)).toBeInTheDocument();
  });
});

describe("cancelamento pela Diretoria", () => {
  it("função ainda não publicada vira mensagem clara, sem erro técnico", async () => {
    mocks.rpc.mockResolvedValue({
      data: null,
      error: {
        code: "PGRST202",
        message: "Could not find the function public.eva_funil_acao_etapa",
      },
    });
    const result = await runDiretoriaCancel("lead-1", " Pedido do cliente ");
    expect(result.unavailable).toBe(true);
    expect(mocks.rpc).toHaveBeenCalledWith("eva_funil_acao_etapa", {
      p_lead: "lead-1",
      p_etapa: "CANCELADO",
      p_motivo: "Pedido do cliente",
      p_confirmar: true,
      p_cobrar_multa: null,
      p_motivo_dispensa: null,
    });
    expect(DIRETORIA_CANCEL_UNAVAILABLE).toMatch(/ainda não está disponível/);
  });

  it("função publicada devolve o resultado", async () => {
    mocks.rpc.mockResolvedValue({ data: { ok: true }, error: null });
    const result = await runDiretoriaCancel("lead-1", "Motivo");
    expect(result.unavailable).toBe(false);
    expect(result.error).toBeNull();
  });
});

describe("contrato da tela e do banco", () => {
  const page = read("src/pages/CrmPage.tsx");
  const migration = read("supabase/migrations/20261027060000_eva_crm_funil_resumo.sql");

  it("a tela lê o ganho do mês do Cockpit e não calcula por conta própria", () => {
    expect(page).toContain("fetchCockpitSnapshot");
    expect(page).toContain("sales.monthCents");
    expect(page).not.toContain("CrmDispatchReadinessPanel");
    expect(page).not.toContain("Revendas veem apenas");
  });

  it("lista e quadro partem da mesma base filtrada e da mesma seleção", () => {
    expect(page).toContain("visibleLeads");
    expect(page).toContain("selectedIds={selectedIds}");
    expect(page.match(/selectedIds=\{selectedIds\}/g)?.length).toBeGreaterThanOrEqual(2);
    expect(page).toContain("changeStage");
  });

  it("a função do banco é só leitura, DEFINER com search_path vazio e só authenticated", () => {
    expect(migration).toMatch(/security definer/);
    expect(migration).toMatch(/set search_path = ''/);
    expect(migration).toMatch(
      /revoke all on function public\.eva_crm_funil_resumo\(uuid, uuid\[\]\) from public, anon, service_role/,
    );
    expect(migration).toMatch(
      /grant execute on function public\.eva_crm_funil_resumo\(uuid, uuid\[\]\) to authenticated/,
    );
    expect(migration).not.toMatch(/\b(delete from|update public\.|insert into public\.)/i);
    expect(migration).toContain("eva_patient_principal_assert");
  });
});
