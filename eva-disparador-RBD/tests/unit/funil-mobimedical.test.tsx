import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { FunnelActionDialog } from "@/components/crm/FunnelActionDialog";
import {
  FUNNEL_LOCK_HINT,
  describeFunnelError,
  describeFunnelResult,
  funnelDropDecision,
  groupStagesByBlock,
  isFunnelPipeline,
  isLockedStage,
  describeDiretoriaCancelResult,
  reconcileFunnel,
  runDiretoriaCancel,
  runFunnelAction,
} from "@/lib/eva/funil-mobimedical";

// Funil único da MobiMedical ligado ao status do cliente (decisão do dono, 26/10).

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));

const read = (file: string) => readFileSync(resolve(process.cwd(), file), "utf8");
const migration = read("supabase/migrations/20261026910000_eva_funil_mobimedical.sql");
const install = read("supabase/migrations/20261026910100_eva_funil_mobimedical_instalar.sql");

const ETAPAS = [
  ["NOVO_LEAD", "Novo lead", "VENDA", "LIVRE"],
  ["EM_CONTATO", "Em contato", "VENDA", "LIVRE"],
  ["QUALIFICADO", "Qualificado", "VENDA", "LIVRE"],
  ["PROPOSTA", "Proposta enviada", "VENDA", "LIVRE"],
  ["DEGUSTACAO", "Degustação", "VENDA", "ACAO"],
  ["AGUARDANDO_PAGAMENTO", "Aguardando pagamento", "VENDA", "AUTOMATICA"],
  ["CLIENTE_ATIVO", "Cliente ativo", "CLIENTES", "AUTOMATICA"],
  ["CORTESIA", "Cortesia", "CLIENTES", "ACAO"],
  ["EM_ATRASO", "Em atraso", "CLIENTES", "AUTOMATICA"],
  ["SUSPENSO", "Suspenso", "CLIENTES", "AUTOMATICA"],
  ["CANCELADO", "Cancelado", "ENCERRADOS", "ACAO"],
  ["PERDIDO", "Perdido / sem interesse", "ENCERRADOS", "LIVRE"],
] as const;
const stages = ETAPAS.map(([funnel_key, name, funnel_block, funnel_mode], position) => ({
  id: `s-${position}`,
  pipeline_id: "p",
  name,
  position,
  color: "slate",
  funnel_key,
  funnel_block,
  funnel_mode,
}));
const byKey = (key: string) => stages.find((stage) => stage.funnel_key === key)!;

// O checkbox do Radix mede o próprio tamanho; o jsdom não tem ResizeObserver.
globalThis.ResizeObserver ??= class {
  observe() {}
  unobserve() {}
  disconnect() {}
} as unknown as typeof ResizeObserver;

beforeEach(() => mocks.rpc.mockReset());
afterEach(cleanup);

describe("quadro do funil", () => {
  it("agrupa as 12 etapas nos 3 blocos, na ordem aprovada", () => {
    const groups = groupStagesByBlock([...stages].reverse());
    expect(groups.map((group) => group.label)).toEqual(["Venda", "Clientes", "Encerrados"]);
    expect(groups.map((group) => group.stages.map((stage) => stage.name))).toEqual([
      [
        "Novo lead",
        "Em contato",
        "Qualificado",
        "Proposta enviada",
        "Degustação",
        "Aguardando pagamento",
      ],
      ["Cliente ativo", "Cortesia", "Em atraso", "Suspenso"],
      ["Cancelado", "Perdido / sem interesse"],
    ]);
  });

  it("só o pipeline com etapas do funil vira quadro em blocos", () => {
    expect(isFunnelPipeline(stages)).toBe(true);
    expect(isFunnelPipeline([{ funnel_key: null }, { funnel_key: undefined }])).toBe(false);
    const other = groupStagesByBlock([{ position: 0, funnel_block: null }]);
    expect(other).toHaveLength(1);
    expect(other[0].label).toBe("Outras etapas");
  });

  it("o cadeado fica só nas etapas que o pagamento muda", () => {
    expect(stages.filter(isLockedStage).map((stage) => stage.funnel_key)).toEqual([
      "AGUARDANDO_PAGAMENTO",
      "CLIENTE_ATIVO",
      "EM_ATRASO",
      "SUSPENSO",
    ]);
    expect(FUNNEL_LOCK_HINT).toBe("Muda sozinha pelo pagamento");
  });
});

describe("soltar um lead numa etapa", () => {
  const vendedor = { isDiretoria: false };
  const diretoria = { isDiretoria: true };

  it("etapas 1 a 4 e Perdido são livres", () => {
    for (const key of ["NOVO_LEAD", "EM_CONTATO", "QUALIFICADO", "PROPOSTA", "PERDIDO"]) {
      expect(funnelDropDecision(byKey(key), vendedor)).toEqual({ kind: "livre" });
    }
  });

  it("Cliente ativo, Em atraso, Suspenso e Aguardando pagamento são recusados em PT-BR", () => {
    for (const key of ["CLIENTE_ATIVO", "EM_ATRASO", "SUSPENSO", "AGUARDANDO_PAGAMENTO"]) {
      const decision = funnelDropDecision(byKey(key), diretoria);
      expect(decision.kind).toBe("bloqueada");
      expect(decision.kind === "bloqueada" && decision.message).toBe(
        `A etapa "${byKey(key).name}" muda sozinha pelo pagamento. Não dá para mover à mão.`,
      );
    }
  });

  it("Degustação é ação para vendedor e Diretoria", () => {
    expect(funnelDropDecision(byKey("DEGUSTACAO"), vendedor)).toEqual({
      kind: "acao",
      action: "DEGUSTACAO",
    });
    expect(funnelDropDecision(byKey("DEGUSTACAO"), diretoria)).toEqual({
      kind: "acao",
      action: "DEGUSTACAO",
    });
  });

  it("Cortesia e Cancelado são só da Diretoria", () => {
    expect(funnelDropDecision(byKey("CORTESIA"), vendedor)).toEqual({
      kind: "bloqueada",
      message: "Só a Diretoria concede cortesia.",
    });
    expect(funnelDropDecision(byKey("CANCELADO"), vendedor)).toEqual({
      kind: "bloqueada",
      message: "Só a Diretoria cancela um cliente.",
    });
    expect(funnelDropDecision(byKey("CORTESIA"), diretoria)).toEqual({
      kind: "acao",
      action: "CORTESIA",
    });
    expect(funnelDropDecision(byKey("CANCELADO"), diretoria)).toEqual({
      kind: "acao",
      action: "CANCELADO",
    });
  });

  it("pipeline de outro produto continua livre", () => {
    expect(
      funnelDropDecision({ name: "Fechado", funnel_key: null, funnel_mode: null }, vendedor),
    ).toEqual({ kind: "livre" });
  });
});

describe("chamadas ao banco", () => {
  it("a ação vai para eva_funil_acao_etapa com o motivo limpo", async () => {
    mocks.rpc.mockResolvedValue({ data: { etapaAtual: "DEGUSTACAO" }, error: null });
    await runFunnelAction("lead-1", "DEGUSTACAO", "  Quer conhecer  ", false);
    expect(mocks.rpc).toHaveBeenCalledWith("eva_funil_acao_etapa", {
      p_lead: "lead-1",
      p_etapa: "DEGUSTACAO",
      p_motivo: "Quer conhecer",
      p_confirmar: false,
    });
  });

  it("o reconciliador recebe a empresa", async () => {
    mocks.rpc.mockResolvedValue({ data: { movidos: 0 }, error: null });
    await reconcileFunnel("empresa-1");
    expect(mocks.rpc).toHaveBeenCalledWith("eva_funil_reconciliar", {
      p_empresa: "empresa-1",
      p_after: null,
      p_limit: 500,
    });
  });

  it("erros técnicos viram PT-BR; mensagens do banco em PT-BR passam", () => {
    expect(describeFunnelError({ message: "clinic_degustacao_disabled" })).toBe(
      "A degustação está desligada para esta empresa.",
    );
    expect(describeFunnelError({ message: "Commercial authority lead outside actor scope" })).toBe(
      "Este lead não está na sua carteira.",
    );
    expect(describeFunnelError({ message: "Só a Diretoria concede cortesia." })).toBe(
      "Só a Diretoria concede cortesia.",
    );
    expect(describeFunnelError({ message: "boom" })).toBe(
      "Não foi possível mudar a etapa agora. Tente de novo.",
    );
  });

  it("degustação pulada avisa o motivo", () => {
    expect(
      describeFunnelResult({ resultado: { outcome: "SKIPPED", skipReason: "FORMER_CUSTOMER" } }),
    ).toEqual({
      ok: false,
      message: "Este contato já foi cliente; a degustação não foi concedida.",
    });
    expect(describeFunnelResult({ resultado: { outcome: "GRANTED" } }).ok).toBe(true);
  });
});

describe("diálogo da ação", () => {
  it("pede motivo e, no cancelamento, a confirmação", () => {
    const onConfirm = vi.fn();
    render(
      <FunnelActionDialog
        request={{ leadId: "l1", leadName: "Contato sintético", action: "CANCELADO" }}
        busy={false}
        onCancel={() => undefined}
        onConfirm={onConfirm}
      />,
    );
    const submit = screen.getByRole("button", { name: "Cancelar cliente" });
    expect(submit).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Motivo"), { target: { value: "Pediu para sair" } });
    expect(submit).toBeDisabled();
    fireEvent.click(screen.getByRole("checkbox"));
    expect(submit).toBeEnabled();
    fireEvent.click(submit);
    expect(onConfirm).toHaveBeenCalledWith("Pediu para sair", true);
  });

  it("no cancelamento com multa mostra a prévia e pede cobrar ou dispensar com motivo", async () => {
    mocks.rpc.mockResolvedValue({
      data: {
        fineCents: 21564,
        canWaive: true,
        fineDestination: "CONFERENCIA",
        remainingMonths: 12,
        accessUntil: "2026-10-27T12:00:00Z",
        canCancel: true,
      },
      error: null,
    });
    const onConfirm = vi.fn();
    render(
      <FunnelActionDialog
        request={{ leadId: "l1", leadName: "Contato sintético", action: "CANCELADO" }}
        busy={false}
        empresaId="e1"
        onCancel={() => undefined}
        onConfirm={onConfirm}
      />,
    );
    const preview = await screen.findByTestId("funil-previa-cancelamento");
    expect(mocks.rpc).toHaveBeenCalledWith("eva_diretoria_cancel_plan_quote", {
      p_empresa: "e1",
      p_lead_or_contract: "l1",
    });
    await screen.findByText("O que fazer com a multa?");
    expect(preview).toHaveTextContent("215,64");
    expect(preview).toHaveTextContent("Termina ao confirmar");
    expect(preview).toHaveTextContent(/pendente para o financeiro conferir/);
    const submit = screen.getByRole("button", { name: "Cancelar cliente" });
    fireEvent.change(screen.getByLabelText("Motivo"), { target: { value: "Pediu para sair" } });
    fireEvent.click(screen.getByRole("checkbox"));
    expect(submit).toBeDisabled();
    fireEvent.click(screen.getByRole("radio", { name: "Dispensar a multa" }));
    expect(submit).toBeDisabled();
    fireEvent.change(screen.getByLabelText("Motivo da dispensa"), {
      target: { value: "Erro na venda" },
    });
    expect(submit).toBeEnabled();
    fireEvent.click(submit);
    expect(onConfirm).toHaveBeenCalledWith("Pediu para sair", true, {
      charge: false,
      waiveReason: "Erro na venda",
    });
  });

  it("o cancelamento manda a decisão da multa para o banco", async () => {
    mocks.rpc.mockResolvedValue({ data: { resultado: { multa: "NA_FILA" } }, error: null });
    const result = await runDiretoriaCancel("l1", " Pedido ", { charge: true, waiveReason: "x" });
    expect(mocks.rpc).toHaveBeenCalledWith("eva_funil_acao_etapa", {
      p_lead: "l1",
      p_etapa: "CANCELADO",
      p_motivo: "Pedido",
      p_confirmar: true,
      p_cobrar_multa: true,
      p_motivo_dispensa: null,
    });
    expect(describeDiretoriaCancelResult(result.data)).toMatch(/cobrança por PIX/);
    expect(describeDiretoriaCancelResult({ resultado: { multa: "RETIDA_FLAG" } })).toMatch(
      /pendente para o financeiro/,
    );
  });

  it("degustação não pede confirmação extra", () => {
    const onConfirm = vi.fn();
    render(
      <FunnelActionDialog
        request={{ leadId: "l1", leadName: "Contato sintético", action: "DEGUSTACAO" }}
        busy={false}
        onCancel={() => undefined}
        onConfirm={onConfirm}
      />,
    );
    expect(screen.queryByRole("checkbox")).toBeNull();
    fireEvent.change(screen.getByLabelText("Motivo"), { target: { value: "Quer testar" } });
    fireEvent.click(screen.getByRole("button", { name: "Iniciar degustação" }));
    expect(onConfirm).toHaveBeenCalledWith("Quer testar", false);
  });
});

describe("migrations do funil", () => {
  it("a guarda recusa no banco as etapas do pagamento, com mensagem em PT-BR", () => {
    expect(migration).toContain("before update of stage_id on public.crm_leads");
    expect(migration).toContain("muda sozinha pelo pagamento. Não dá para mover à mão.");
    expect(migration).toContain("hint='funil_etapa_automatica'");
  });

  it("as ações usam as RPCs que já existem", () => {
    expect(migration).toContain("public.eva_clinic_degustacao_grant(");
    expect(migration).toContain(
      "public.eva_clinic_courtesy_set(l.empresa_id,array[l.id],true,p_motivo,30)",
    );
    expect(migration).toContain("Só a Diretoria concede cortesia.");
    expect(migration).toContain("Confirme o cancelamento antes de continuar.");
  });

  it("os eventos combinados disparam a sincronia, sem handoff de agente", () => {
    for (const event of [
      "status.changed",
      "payment.received",
      "trial.started",
      "trial.ended",
      "courtesy.granted",
      "courtesy.revoked",
    ]) {
      expect(migration).toContain(`'${event}'`);
    }
    expect(migration).toContain(
      "after insert or update of active on public.crm_contact_suppressions",
    );
    expect(migration).toContain("eva.crm_lead_materialization_no_handoff");
  });

  it("a instalação arquiva o duplicado sem apagar e conta antes e depois", () => {
    expect(install).toContain("40458c2a-0493-4e48-aad1-fcde5036d23d");
    expect(install).toContain("archived_at=coalesce(archived_at,now())");
    expect(install).not.toMatch(/\bdelete\s+from\b/i);
    expect(install).toContain("funil MobiMedical antes");
    expect(install).toContain("funil MobiMedical depois");
  });
});
