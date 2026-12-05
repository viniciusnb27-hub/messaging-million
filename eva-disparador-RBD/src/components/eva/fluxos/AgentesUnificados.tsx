import { useCallback, useEffect, useMemo, useState } from "react";
import { useSearchParams } from "react-router-dom";
import { ArrowUpRight, Bot, Smartphone } from "lucide-react";
import { toast } from "sonner";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { EmptyState, GlassCard, StatusBadge } from "@/components/eva";
import { AgentDetail } from "@/components/agents/AgentDetail";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  agentFunctionLabel,
  chipCountLabel,
  isAgentOn,
  shortText,
  visibleAgents,
} from "@/lib/eva/agents-view";
import {
  ROBOTS,
  countOrDash,
  fetchAgentVersions,
  fetchOverview,
  fetchSupervisorSummary,
  formatCents,
  isRobotKey,
  restoreAgentPrompt,
  robotErrorText,
  robotStatusLabel,
  saveRuntime,
  snapshotAgentPrompt,
  type Overview,
  type Runtime,
  type SupervisorSummary,
  type TodayNumbers,
  type VersionRow,
  DEFAULT_RUNTIME,
  EMPTY_METRICS_7D,
  type Metrics7d,
  type RoleGroup,
} from "@/lib/eva/agentes-unificados";
import { fetchPublicosOverview, type PublicosOverview } from "@/lib/eva/publicos";
import { DesempenhoPanel } from "./agentes/DesempenhoPanel";
import { GroupSection } from "./agentes/GroupSection";
import { PublicosTree } from "./agentes/PublicosTree";
import { RobotEditor } from "./RobotEditor";
import { RuntimeFields } from "./RuntimeFields";
import { VersionList } from "./VersionList";

type AgentRow = {
  id: string;
  name: string;
  type: string;
  status: string;
  agent_config:
    | { product_service_description: string | null }
    | { product_service_description: string | null }[]
    | null;
  agent_devices: { lifecycle: string }[] | null;
};

type Card = {
  id: string;
  kind: "agent" | "robot";
  /** null = agente ainda sem grupo ("Sem grupo"). */
  group: RoleGroup | null;
  metrics: Metrics7d;
  name: string;
  tag: string;
  funcao: string;
  product: string;
  chips: string;
  /** null = sempre ativo; undefined = não foi possível ler. */
  on: boolean | null | undefined;
  today: TodayNumbers;
};

const EMPTY_TODAY: TodayNumbers = { conversas: null, vendas: null, custoCents: null, extra: null };

function AgentCardView({ card, onOpen }: { card: Card; onOpen: () => void }) {
  return (
    <button
      type="button"
      onClick={onOpen}
      className="group block h-full w-full text-left"
      data-testid="agente-unificado-card"
      data-kind={card.kind}
    >
      <GlassCard className="flex h-full min-h-48 flex-col p-5 transition group-hover:border-primary/40 group-hover:bg-primary/[0.03]">
        <div className="flex items-start justify-between gap-3">
          <div className="min-w-0">
            <h2 className="truncate text-base font-semibold">{card.name}</h2>
            <p className="text-xs text-muted-foreground">{card.tag}</p>
          </div>
          <ArrowUpRight className="size-4 shrink-0 text-muted-foreground transition group-hover:text-primary" />
        </div>
        <p className="mt-2 text-sm leading-6 text-muted-foreground">{card.funcao}</p>
        <p className="mt-1 text-xs text-muted-foreground">Produto: {card.product}</p>
        <div className="mt-3 flex flex-wrap items-center gap-2">
          <StatusBadge tone={card.on ? "success" : "neutral"}>
            {card.on === undefined ? "Sem leitura" : robotStatusLabel(card.on)}
          </StatusBadge>
          <span className="inline-flex items-center gap-1 text-xs text-muted-foreground">
            <Smartphone className="size-3.5" />
            {card.chips}
          </span>
        </div>
        <dl className="mt-auto grid grid-cols-3 gap-2 border-t border-border/50 pt-3 text-center">
          <div>
            <dd className="text-base font-semibold">{countOrDash(card.today.conversas)}</dd>
            <dt className="text-[11px] text-muted-foreground">Conversas hoje</dt>
          </div>
          <div>
            <dd className="text-base font-semibold">{countOrDash(card.today.vendas)}</dd>
            <dt className="text-[11px] text-muted-foreground">Vendas hoje</dt>
          </div>
          <div>
            <dd className="text-base font-semibold">{formatCents(card.today.custoCents)}</dd>
            <dt className="text-[11px] text-muted-foreground">IA hoje</dt>
          </div>
        </dl>
      </GlassCard>
    </button>
  );
}

/** Agente real: editor de /agents (F13) + IA, voz e versões. */
function AgentPanel({
  empresaId,
  agentId,
  voiceAllowed,
  onBack,
  onChanged,
}: {
  empresaId: string;
  agentId: string;
  voiceAllowed: boolean;
  onBack: () => void;
  onChanged: () => void;
}) {
  const [reload, setReload] = useState(0);
  const [runtime, setRuntime] = useState<Runtime>(DEFAULT_RUNTIME);
  const [versions, setVersions] = useState<VersionRow[]>([]);
  const [busy, setBusy] = useState(false);

  const load = useCallback(async () => {
    try {
      const r = await fetchAgentVersions(empresaId, agentId);
      setRuntime(r.runtime);
      setVersions(r.versions);
    } catch {
      /* sem permissão ou sem rede: o editor do texto continua funcionando */
    }
  }, [empresaId, agentId]);

  useEffect(() => {
    void load();
  }, [load]);

  const saveAi = async () => {
    setBusy(true);
    try {
      await saveRuntime(empresaId, `agent:${agentId}`, runtime);
      toast.success("IA e voz salvas.");
      onChanged();
    } catch (e) {
      toast.error(robotErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  const restore = async (version: number) => {
    setBusy(true);
    try {
      await restoreAgentPrompt(empresaId, agentId, version);
      toast.success(`Voltou para a versão ${version}.`);
      setReload((n) => n + 1);
      await load();
      onChanged();
    } catch (e) {
      toast.error(robotErrorText(e));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="space-y-5">
      <AgentDetail
        key={reload}
        agentId={agentId}
        onBack={onBack}
        onChanged={onChanged}
        onPromptSaved={(next, previous) => {
          void snapshotAgentPrompt(empresaId, agentId, next, previous)
            .then(load)
            .catch(() => toast.error("O texto foi salvo, mas a versão não foi registrada."));
        }}
      />
      <GlassCard className="space-y-4 p-5" data-testid="agente-ia-voz">
        <h3 className="text-sm font-medium">IA e voz</h3>
        <RuntimeFields
          idPrefix="agente"
          value={runtime}
          onChange={setRuntime}
          voiceAllowed={voiceAllowed}
          showAi
          showVoice
        />
        <Button onClick={() => void saveAi()} disabled={busy}>
          Salvar IA e voz
        </Button>
      </GlassCard>
      <GlassCard className="space-y-3 p-5">
        <h3 className="text-sm font-medium">Versões do texto</h3>
        <VersionList versions={versions} busy={busy} onRestore={(v) => void restore(v)} />
      </GlassCard>
    </div>
  );
}

/**
 * Aba "Agentes" de Fluxos e Agentes: um cartão por agente real (venda, atendimento) e por robô
 * (follow-up, cobrança, pós-consulta, conciliação, humano B2B, supervisor). O detalhe abre na
 * mesma tela com ?agente=<id do agente ou chave do robô>.
 */
export function AgentesUnificados({ empresaId: empresaProp }: { empresaId?: string }) {
  const runtimeCtx = useEvaV11Runtime();
  const empresaId = empresaProp ?? runtimeCtx.data?.empresaId ?? undefined;
  const [params, setParams] = useSearchParams();
  const selected = params.get("agente");

  const [agents, setAgents] = useState<AgentRow[]>([]);
  const [overview, setOverview] = useState<Overview | null>(null);
  const [supervisor, setSupervisor] = useState<SupervisorSummary | null>(null);
  const [loading, setLoading] = useState(true);
  const [partial, setPartial] = useState(false);
  const [publicos, setPublicos] = useState<PublicosOverview | null>(null);
  const [publicosLoading, setPublicosLoading] = useState(true);
  const [publicosFailed, setPublicosFailed] = useState(false);
  const canEdit = runtimeCtx.data?.ownerCLevel === true;

  const loadPublicos = useCallback(async () => {
    if (!empresaId) return;
    setPublicosLoading(true);
    try {
      setPublicos(await fetchPublicosOverview(empresaId));
      setPublicosFailed(false);
    } catch {
      setPublicosFailed(true);
    } finally {
      setPublicosLoading(false);
    }
  }, [empresaId]);

  const load = useCallback(async () => {
    if (!empresaId) return;
    const [agentsRes, ov, sup] = await Promise.all([
      supabase
        .from("agents")
        .select(
          "id, name, type, status, agent_config(product_service_description), agent_devices(lifecycle)",
        )
        .order("created_at", { ascending: true }),
      fetchOverview(empresaId).catch(() => null),
      fetchSupervisorSummary(empresaId),
    ]);
    setAgents(visibleAgents((agentsRes.data ?? []) as unknown as AgentRow[]));
    setOverview(ov);
    setSupervisor(sup);
    setPartial(ov === null);
    setLoading(false);
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  useEffect(() => {
    void loadPublicos();
  }, [loadPublicos]);

  const cards = useMemo<Card[]>(() => {
    const agentCards = agents.map<Card>((a) => {
      const cfg = Array.isArray(a.agent_config) ? a.agent_config[0] : a.agent_config;
      const ov = overview?.agents.find((x) => x.id === a.id);
      return {
        id: a.id,
        kind: "agent",
        group: ov?.roleGroup ?? null,
        metrics: ov?.metrics7d ?? EMPTY_METRICS_7D,
        name: a.name,
        tag: `Agente · ${agentFunctionLabel(a.type)}`,
        funcao: shortText(cfg?.product_service_description, 110),
        product: cfg?.product_service_description ? "descrito no agente" : "ainda não descrito",
        chips: chipCountLabel(
          (a.agent_devices ?? []).filter((d) => d.lifecycle === "active").length,
        ),
        on: isAgentOn(a),
        today: ov?.today ?? EMPTY_TODAY,
      };
    });
    const robotCards = ROBOTS.map<Card>((r) => {
      const ov = overview?.robots.find((x) => x.key === r.key);
      const on =
        r.key === "supervisor"
          ? supervisor
            ? supervisor.enabled
            : undefined
          : ov
            ? ov.enabled
            : undefined;
      const today = { ...(ov?.today ?? EMPTY_TODAY) };
      if (r.key === "supervisor") today.conversas = supervisor?.checksToday ?? null;
      return {
        id: r.key,
        kind: "robot",
        group: r.group,
        metrics: EMPTY_METRICS_7D,
        name: r.name,
        tag: `Robô · ${r.level}`,
        funcao: r.funcao,
        product: r.product,
        chips: r.sendsMessages ? "Chips da conversa" : "Não usa chip",
        on,
        today,
      };
    });
    return [...agentCards, ...robotCards];
  }, [agents, overview, supervisor]);

  const agentChoices = useMemo(() => agents.map((a) => ({ id: a.id, name: a.name })), [agents]);

  const renderCards = (group: RoleGroup | null) => {
    const list = cards.filter((c) => c.group === group);
    if (list.length === 0) {
      return (
        <EmptyState
          title="Nenhum agente neste grupo"
          description="Abra um agente e escolha este grupo para ele aparecer aqui."
          icon={Bot}
        />
      );
    }
    return (
      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        {list.map((card) => (
          <AgentCardView key={`${card.kind}-${card.id}`} card={card} onOpen={() => open(card.id)} />
        ))}
      </div>
    );
  };

  const close = () => {
    const next = new URLSearchParams(params);
    next.delete("agente");
    setParams(next);
    void load();
    void loadPublicos();
  };
  const open = (id: string) => {
    const next = new URLSearchParams(params);
    next.set("agente", id);
    setParams(next);
  };

  if (!empresaId) {
    return (
      <EmptyState
        title="Escolha uma empresa"
        description="Os agentes aparecem quando uma empresa está selecionada."
        icon={Bot}
      />
    );
  }

  if (selected) {
    const voiceAllowed = overview?.voiceFlag ?? false;
    if (isRobotKey(selected)) {
      return (
        <RobotEditor
          key={selected}
          empresaId={empresaId}
          robot={selected}
          voiceAllowed={voiceAllowed}
          supervisor={supervisor}
          onBack={close}
          onChanged={() => void load()}
        />
      );
    }
    return (
      <AgentPanel
        empresaId={empresaId}
        agentId={selected}
        voiceAllowed={voiceAllowed}
        onBack={close}
        onChanged={() => void load()}
      />
    );
  }

  if (loading) {
    return (
      <GlassCard className="flex justify-center py-16">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </GlassCard>
    );
  }

  return (
    <div className="space-y-4" data-testid="agentes-unificados">
      <p className="text-sm text-muted-foreground">
        Os agentes que vendem e atendem e os robôs que trabalham por trás. Toque em um para editar o
        que ele diz.
      </p>
      {partial ? (
        <p className="text-sm text-muted-foreground" data-testid="agentes-parcial">
          Não foi possível ler os números de hoje. Os cartões continuam abertos para edição.
        </p>
      ) : null}
      <GroupSection
        title="Venda"
        description="Agentes que abordam e vendem. A árvore mostra qual agente atende cada público."
        testId="grupo-venda"
      >
        <PublicosTree
          empresaId={empresaId}
          data={publicos}
          loading={publicosLoading}
          failed={publicosFailed}
          canEdit={canEdit}
          agents={agentChoices}
          onRetry={() => void loadPublicos()}
          onChanged={() => {
            void loadPublicos();
            void load();
          }}
          onOpenAgent={open}
        />
        {renderCards("venda")}
      </GroupSection>
      <GroupSection
        title="Suporte"
        description="Quem atende e resolve dúvidas de clientes e leads."
        testId="grupo-suporte"
      >
        {renderCards("suporte")}
      </GroupSection>
      <GroupSection
        title="Pós-venda e Cobrança"
        description="Follow-up, cobrança, pós-consulta e conferência de pagamentos."
        testId="grupo-pos-venda"
      >
        {renderCards("pos_venda")}
      </GroupSection>
      {cards.some((c) => c.group === null) ? (
        <GroupSection
          title="Sem grupo"
          description="Agentes que ainda não têm grupo. Abra um e escolha Venda, Suporte ou Pós-venda."
          testId="grupo-sem-grupo"
        >
          {renderCards(null)}
        </GroupSection>
      ) : null}
      <DesempenhoPanel
        agents={cards
          .filter((c) => c.kind === "agent")
          .map((c) => ({ id: c.id, name: c.name, metrics: c.metrics }))}
      />
    </div>
  );
}

export default AgentesUnificados;
