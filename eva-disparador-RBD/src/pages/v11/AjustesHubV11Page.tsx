import { useEffect, useState, type ReactNode } from "react";
import { Link } from "react-router-dom";
import { useQuery } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva/primitives";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useIntegrationsData } from "@/components/integrations/use-integrations-data";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  AJUSTES_GROUPS,
  monthLabelPt,
  nfseChecklist,
  previousPeriodMonth,
  type AjustesRow,
  type AjustesTone,
} from "@/lib/eva/ajustes-central";
import { callEvaV11ReadModel } from "@/lib/eva/v11/api";
import { createRpcCaller } from "@/lib/eva/rpc";
import { normalizeNfseOverview } from "@/lib/eva/nfse";
import { useTorreControle } from "@/hooks/useSystemHealth";
import { parseTransactionalTestMode } from "@/lib/eva/torre-controle";
import type { MonthCloseReport } from "@/lib/eva/finance/month-close-export";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

export { AJUSTES_GROUPS } from "@/lib/eva/ajustes-central";

const monthCloseRpc = createRpcCaller("eva_month_close_rpc_failed");

type RowState = { tone: AjustesTone; label: string; detail?: ReactNode };
const NO_READ: RowState = { tone: "neutral", label: "Sem leitura" };
const READING: RowState = { tone: "neutral", label: "Lendo…" };

function useNfseState(empresaId: string): RowState {
  const query = useQuery({
    queryKey: ["eva-v11", "ajustes-nfse", empresaId],
    retry: false,
    staleTime: 30_000,
    queryFn: async () =>
      normalizeNfseOverview(
        await callEvaV11ReadModel<unknown>("eva_nfse_overview", {
          p_empresa_id: empresaId,
          p_status: null,
          p_limit: 1,
        }),
      ),
  });
  if (query.isLoading) return READING;
  if (query.isError || !query.data) return NO_READ;
  const items = nfseChecklist(query.data);
  const pending = items.filter((item) => !item.ok);
  const detail = (
    <ul className="mt-2 space-y-1 text-xs text-muted-foreground">
      {items.map((item) => (
        <li key={item.label}>
          <span className={item.ok ? "text-success" : "text-warning"}>
            {item.ok ? "OK" : "Falta"}
          </span>{" "}
          {item.label}
        </li>
      ))}
    </ul>
  );
  return pending.length
    ? { tone: "warning", label: `Falta ${pending.length} de ${items.length}`, detail }
    : { tone: "success", label: "Pronto para emitir", detail };
}

function useMonthCloseState(empresaId: string): RowState {
  const month = previousPeriodMonth();
  const query = useQuery({
    queryKey: ["eva-v11", "ajustes-month-close", empresaId, month],
    retry: false,
    staleTime: 60_000,
    queryFn: () =>
      monthCloseRpc<MonthCloseReport>("eva_finance_month_close_report", {
        p_empresa_id: empresaId,
        p_period_month: `${month}-01`,
      }),
  });
  if (query.isLoading) return READING;
  if (query.isError || !query.data) return NO_READ;
  const name = monthLabelPt(month);
  return query.data.closed
    ? { tone: "success", label: `${name} fechado` }
    : { tone: "warning", label: `${name} nunca fechado` };
}

function useIntegrationsState(empresaId: string): RowState {
  const data = useIntegrationsData(empresaId);
  const counts = data?.counts;
  if (!counts || !counts.total) return NO_READ;
  const label = `${counts.working} de ${counts.total} funcionando`;
  if (counts.error) return { tone: "danger", label: `${counts.error} com erro · ${label}` };
  return { tone: counts.working === counts.total ? "success" : "neutral", label };
}

/** Modo teste vem da Torre de controle (RPC só do dono); sem acesso, fica "Sem leitura". */
function useWhatsappState(): RowState {
  const torre = useTorreControle(true);
  if (torre.isLoading) return READING;
  const testMode = parseTransactionalTestMode(torre.data);
  if (testMode === null) {
    return {
      ...NO_READ,
      detail: (
        <p className="mt-2 text-xs text-muted-foreground">O modo teste é lido no servidor.</p>
      ),
    };
  }
  if (testMode) {
    return {
      tone: "warning",
      label: "Modo teste ligado",
      detail: (
        <p className="mt-2 text-xs font-medium text-warning">
          MODO TESTE — cobranças e boas-vindas não saem
        </p>
      ),
    };
  }
  return { tone: "success", label: "Saindo de verdade" };
}

function Row({ row, state }: { row: AjustesRow; state?: RowState }) {
  return (
    <div className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between">
      <div className="min-w-0">
        <div className="flex flex-wrap items-center gap-2">
          <p className="font-semibold text-foreground">{row.label}</p>
          {state ? <StatusBadge tone={state.tone}>{state.label}</StatusBadge> : null}
        </div>
        <p className="mt-1 text-sm text-muted-foreground">{row.description}</p>
        {state?.detail}
      </div>
      <Button asChild variant="outline" className="min-h-11 w-full shrink-0 sm:w-auto">
        <Link to={row.href}>{row.action}</Link>
      </Button>
    </div>
  );
}

function Groups({ empresaId }: { empresaId: string }) {
  const states: Record<string, RowState> = {
    nfse: useNfseState(empresaId),
    monthClose: useMonthCloseState(empresaId),
    integrations: useIntegrationsState(empresaId),
    whatsapp: useWhatsappState(),
  };
  return (
    <div className="space-y-8">
      {AJUSTES_GROUPS.map((group) => (
        <section key={group.id} id={group.id} className="scroll-mt-24 space-y-3">
          <h2 className="text-lg font-semibold text-foreground">{group.label}</h2>
          <GlassCard as="div" className="divide-y divide-border/60">
            {group.rows.map((row) => (
              <Row key={row.key} row={row} state={row.live ? states[row.live] : undefined} />
            ))}
          </GlassCard>
        </section>
      ))}
    </div>
  );
}

function FlagsPanel({ context }: { context: EvaV11RuntimeContext }) {
  const flags = Object.entries(context.featureFlags ?? {}).sort(([a], [b]) => a.localeCompare(b));
  return (
    <section id="flags" className="scroll-mt-24 space-y-3">
      <h2 className="text-lg font-semibold text-foreground">Flags da empresa (só leitura)</h2>
      <GlassCard as="div" className="p-4">
        {flags.length === 0 ? (
          <p className="text-sm text-muted-foreground">Sem leitura das flags.</p>
        ) : (
          <ul className="grid gap-2 sm:grid-cols-2">
            {flags.map(([name, on]) => (
              <li key={name} className="flex items-center justify-between gap-3 text-sm">
                <span className="min-w-0 break-all text-foreground">{name}</span>
                <StatusBadge tone={on ? "success" : "neutral"}>
                  {on ? "Ligada" : "Desligada"}
                </StatusBadge>
              </li>
            ))}
          </ul>
        )}
      </GlassCard>
    </section>
  );
}

export default function AjustesHubV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const [active, setActive] = useState<string>(AJUSTES_GROUPS[0].id);

  useEffect(() => {
    const hash = window.location.hash.replace("#", "");
    if (hash) document.getElementById(hash)?.scrollIntoView();
  }, []);

  if (runtime.isLoading) return <V11ReadModelLoading />;
  const allowed = context?.ownerCLevel === true && context.capabilities.includes("executive.read");
  if (!allowed || !context) return <OwnerOnlyNotice title="Acesso restrito à Diretoria" />;

  const goTo = (id: string) => {
    setActive(id);
    document.getElementById(id)?.scrollIntoView({ behavior: "smooth", block: "start" });
  };
  const pills = [
    ...AJUSTES_GROUPS.map((group) => ({ id: group.id, label: group.label })),
    { id: "flags", label: "Flags" },
  ];

  return (
    <div className="min-w-0 space-y-6 pb-8" data-testid="ajustes-hub">
      <PageHeader
        eyebrow="Sistema EVA"
        title="Ajustes da EVA"
        description="Central de orientação: o estado de cada ajuste e o botão que leva à tela que o executa."
      />
      <nav
        aria-label="Grupos de ajustes"
        className="-mx-4 flex gap-2 overflow-x-auto px-4 pb-1 sm:mx-0 sm:px-0"
      >
        {pills.map((item) => (
          <button
            key={item.id}
            type="button"
            onClick={() => goTo(item.id)}
            aria-current={active === item.id ? "true" : undefined}
            className="eva-chip-surface min-h-11 shrink-0 rounded-full px-4 text-sm font-medium text-muted-foreground transition hover:text-foreground aria-[current=true]:bg-primary aria-[current=true]:text-primary-foreground"
          >
            {item.label}
          </button>
        ))}
      </nav>
      <Groups empresaId={context.empresaId} />
      <FlagsPanel context={context} />
    </div>
  );
}
