import { useCallback, useEffect, useRef, useState } from "react";
import { Link } from "react-router-dom";
import {
  Activity,
  ArrowUpRight,
  MessageCircle,
  Megaphone,
  Percent,
  RefreshCw,
  Send,
  Stethoscope,
  TrendingUp,
  Zap,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { supabase } from "@/integrations/supabase/client";
import { GlassCard, MetricCard, PageHeader, StatusBadge } from "@/components/eva";
import { useAuth } from "@/hooks/useAuth";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { cn } from "@/lib/utils";

interface DashboardStats {
  prospectedToday: number;
  prospectedMonth: number;
  runningBlasts: number;
  repliesMonth: number;
  replyRate: number;
  clinicAccountsToday: number;
  clinicAccountsMonth: number;
  conversionRate: number;
  monthlyMessages: number;
}

type MetricCardSource = {
  title: string;
  value: string | number;
  icon: typeof Send;
  tone: "neutral" | "info" | "success" | "warning" | "danger";
  helper?: string;
  delta?: string;
};

const emptyStats: DashboardStats = {
  prospectedToday: 0,
  prospectedMonth: 0,
  runningBlasts: 0,
  repliesMonth: 0,
  replyRate: 0,
  clinicAccountsToday: 0,
  clinicAccountsMonth: 0,
  conversionRate: 0,
  monthlyMessages: 0,
};

type DashboardReport = {
  summary?: {
    prospected?: number;
    running_campaigns?: number;
    replies?: number;
    reply_rate?: number;
    clinic_accounts?: number;
    conversion_rate?: number;
    messages?: number;
  };
  daily?: Array<{
    date?: string;
    prospected?: number;
    clinic_accounts?: number;
  }>;
};

type DashboardMetricsDiagnostic = {
  source: "get_operational_report";
  category: "authorization" | "rpc_contract" | "schema_contract" | "unknown";
  code: string;
};

export function getDashboardMetricsDiagnostic(error: unknown): DashboardMetricsDiagnostic {
  const rawCode =
    typeof error === "object" && error && "code" in error ? String(error.code) : "unknown";

  return {
    source: "get_operational_report",
    category:
      rawCode === "42501"
        ? "authorization"
        : rawCode === "PGRST202"
          ? "rpc_contract"
          : rawCode.startsWith("42")
            ? "schema_contract"
            : "unknown",
    code: rawCode,
  };
}

function asMetric(value: unknown) {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

function saoPauloDateKey(date: Date) {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  }).formatToParts(date);
  const values = Object.fromEntries(parts.map((part) => [part.type, part.value]));
  return `${values.year}-${values.month}-${values.day}`;
}

function getFirstName(fullName: unknown, email: string | undefined) {
  const source =
    typeof fullName === "string" && fullName.trim() ? fullName.trim() : email?.split("@")[0];

  return source?.split(/\s+/)[0] || "você";
}

export default function Dashboard() {
  const { user } = useAuth();
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const [stats, setStats] = useState<DashboardStats>(emptyStats);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [lastUpdated, setLastUpdated] = useState<Date | null>(null);
  const [loadedEmpresaId, setLoadedEmpresaId] = useState<string | null>(null);
  const requestVersion = useRef(0);
  const firstName = getFirstName(user?.user_metadata?.full_name, user?.email);

  const fetchStats = useCallback(async () => {
    const requestId = ++requestVersion.current;
    setLoading(true);
    setStats(emptyStats);
    setLastUpdated(null);
    setLoadedEmpresaId(null);
    setError(null);

    if (!empresaId) {
      setLoading(false);
      setError("Selecione uma operação ativa para carregar os indicadores.");
      return;
    }

    try {
      const now = new Date();
      const monthStart = new Date(now.getFullYear(), now.getMonth(), 1);
      const { data, error: reportError } = await supabase.rpc("get_operational_report", {
        p_empresa_id: empresaId,
        p_filters: { from: monthStart.toISOString(), to: now.toISOString() },
      });
      if (reportError) throw reportError;
      if (requestId !== requestVersion.current) return;

      const report = (data ?? {}) as DashboardReport;
      const summary = report.summary ?? {};
      const today = report.daily?.find((point) => point.date === saoPauloDateKey(now));

      setStats({
        prospectedToday: asMetric(today?.prospected),
        prospectedMonth: asMetric(summary.prospected),
        runningBlasts: asMetric(summary.running_campaigns),
        repliesMonth: asMetric(summary.replies),
        replyRate: asMetric(summary.reply_rate),
        clinicAccountsToday: asMetric(today?.clinic_accounts),
        clinicAccountsMonth: asMetric(summary.clinic_accounts),
        conversionRate: asMetric(summary.conversion_rate),
        monthlyMessages: asMetric(summary.messages),
      });
      setLastUpdated(new Date());
      setLoadedEmpresaId(empresaId);
    } catch (fetchError) {
      if (requestId !== requestVersion.current) return;
      console.error("dashboard_metrics_failed", getDashboardMetricsDiagnostic(fetchError));
      setLoadedEmpresaId(empresaId);
      setError("Não foi possível atualizar as métricas desta operação agora.");
    } finally {
      if (requestId === requestVersion.current) setLoading(false);
    }
  }, [empresaId]);

  useEffect(() => {
    if (runtime.isLoading) {
      requestVersion.current += 1;
      setLoading(true);
      setStats(emptyStats);
      setLastUpdated(null);
      setLoadedEmpresaId(null);
      return;
    }
    void fetchStats();

    return () => {
      requestVersion.current += 1;
    };
  }, [fetchStats, runtime.isLoading]);

  const isContextLoading =
    runtime.isLoading || loading || (Boolean(empresaId) && loadedEmpresaId !== empresaId);

  const performanceCards: MetricCardSource[] = [
    {
      title: "Prospectados no mês",
      value: stats.prospectedMonth.toLocaleString("pt-BR"),
      icon: Send,
      tone: "info",
      helper: "Volume confirmado desde o início do período.",
    },
    {
      title: "Respostas no mês",
      value: stats.repliesMonth.toLocaleString("pt-BR"),
      icon: MessageCircle,
      tone: "success",
      helper: "Leads únicos que responderam depois do disparo.",
    },
    {
      title: "Taxa de resposta",
      value: `${stats.replyRate}%`,
      icon: TrendingUp,
      tone: "info",
      helper: "Respostas em relação aos contatos prospectados.",
    },
    {
      title: "Mensagens no mês",
      value: stats.monthlyMessages.toLocaleString("pt-BR"),
      icon: Zap,
      tone: "warning",
      helper: "Mensagens recebidas no período atual.",
    },
  ];

  const renderLoadingCards = (amount: number) => (
    <div
      className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4"
      role="status"
      aria-label="Carregando métricas"
    >
      {Array.from({ length: amount }, (_, index) => (
        <GlassCard key={index} className="p-5">
          <div className="flex items-start justify-between gap-3">
            <Skeleton className="size-11 rounded-2xl" />
            <Skeleton className="size-2 rounded-full" />
          </div>
          <div className="mt-5 space-y-2">
            <Skeleton className="h-4 w-28" />
            <Skeleton className="h-9 w-24" />
            <Skeleton className="h-4 w-40" />
          </div>
        </GlassCard>
      ))}
    </div>
  );

  const updatedAt = lastUpdated
    ? lastUpdated.toLocaleTimeString("pt-BR", { hour: "2-digit", minute: "2-digit" })
    : "Aguardando";
  const responseRing = Math.min(Math.max(stats.replyRate, 0), 100);

  return (
    <div className="space-y-6 pb-6">
      <PageHeader
        eyebrow="Visão geral"
        title={`Olá, ${firstName}. Este é o ritmo da sua operação.`}
        description="Acompanhe volume, respostas e conversão sem perder o contexto das campanhas em andamento."
        meta={[
          { label: "Operação", value: "Ativa", tone: "success" },
          { label: "Atualização", value: updatedAt, tone: "info" },
        ]}
        actions={
          <Button
            size="sm"
            className="h-10 rounded-full px-4 text-sm font-semibold shadow-[0_10px_28px_rgba(0,165,189,0.22)]"
            onClick={() => void fetchStats()}
            disabled={isContextLoading}
          >
            <RefreshCw className={cn("size-4", isContextLoading && "animate-spin")} />
            Atualizar indicadores
          </Button>
        }
      />

      {!isContextLoading && error ? (
        <GlassCard className="border-destructive/25 bg-[linear-gradient(145deg,rgba(74,24,43,0.72),rgba(35,19,35,0.78))] p-3.5 sm:p-4">
          <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
            <div className="flex min-w-0 items-center gap-3">
              <StatusBadge tone="danger">Falha de atualização</StatusBadge>
              <p className="min-w-0 text-sm text-foreground">{error}</p>
            </div>
            <Button
              variant="outline"
              size="sm"
              className="h-9 shrink-0 rounded-xl"
              onClick={() => void fetchStats()}
              disabled={isContextLoading}
            >
              Tentar novamente
            </Button>
          </div>
        </GlassCard>
      ) : null}
      {isContextLoading ? (
        <div className="grid gap-5 xl:grid-cols-[1.22fr_0.9fr]">
          <GlassCard className="min-h-[19rem] p-5">
            <Skeleton className="h-full min-h-72 w-full rounded-[1.4rem]" />
          </GlassCard>
          <GlassCard className="min-h-[19rem] p-5">
            <Skeleton className="h-full min-h-72 w-full rounded-[1.4rem]" />
          </GlassCard>
        </div>
      ) : (
        <section className="grid gap-5 xl:grid-cols-[1.22fr_0.9fr]">
          <GlassCard className="relative overflow-hidden p-5 sm:p-6">
            <div className="absolute -right-20 -top-20 size-64 rounded-full bg-cyan-400/10 blur-3xl" />
            <div className="relative flex flex-col gap-5">
              <div className="flex flex-col gap-4 sm:flex-row sm:items-center">
                <div
                  className="grid size-24 shrink-0 place-items-center rounded-full p-2 shadow-[0_0_38px_rgba(0,165,189,0.15)]"
                  style={{
                    background: `conic-gradient(#00a5bd ${responseRing}%, rgba(148, 208, 222, 0.16) 0)`,
                  }}
                >
                  <div className="grid size-full place-items-center rounded-full bg-[#0b2841] text-center shadow-inner shadow-black/25">
                    <strong className="text-2xl font-semibold tracking-[-0.06em] text-white">
                      {stats.replyRate}%
                    </strong>
                    <span className="-mt-1 text-[0.58rem] font-semibold uppercase tracking-[0.18em] text-white/75">
                      resposta
                    </span>
                  </div>
                </div>
                <div className="min-w-0">
                  <StatusBadge tone={stats.runningBlasts > 0 ? "success" : "neutral"}>
                    {stats.runningBlasts > 0 ? "Cadência em andamento" : "Cadência pronta"}
                  </StatusBadge>
                  <h2 className="mt-3 text-xl font-semibold tracking-[-0.035em] text-foreground sm:text-[1.5rem]">
                    {stats.runningBlasts > 0
                      ? `${stats.runningBlasts} campanha${stats.runningBlasts === 1 ? "" : "s"} em execução.`
                      : "Sua próxima campanha pode começar agora."}
                  </h2>
                  <p className="mt-2 max-w-xl text-sm leading-6 text-muted-foreground">
                    A leitura abaixo reúne apenas dados confirmados pelos seus dispositivos e pelo
                    Inbox.
                  </p>
                </div>
              </div>

              <div className="grid gap-3 sm:grid-cols-3">
                <div className="rounded-[1.1rem] border border-border bg-foreground/[0.035] p-3.5">
                  <p className="text-xs text-muted-foreground">Enviados hoje</p>
                  <p className="mt-2 text-2xl font-semibold tracking-[-0.04em] text-foreground">
                    {stats.prospectedToday.toLocaleString("pt-BR")}
                  </p>
                </div>
                <div className="rounded-[1.1rem] border border-border bg-foreground/[0.035] p-3.5">
                  <p className="text-xs text-muted-foreground">Respostas no mês</p>
                  <p className="mt-2 text-2xl font-semibold tracking-[-0.04em] text-foreground">
                    {stats.repliesMonth.toLocaleString("pt-BR")}
                  </p>
                </div>
                <div className="rounded-[1.1rem] border border-border bg-foreground/[0.035] p-3.5">
                  <p className="text-xs text-muted-foreground">Mensagens no mês</p>
                  <p className="mt-2 text-2xl font-semibold tracking-[-0.04em] text-foreground">
                    {stats.monthlyMessages.toLocaleString("pt-BR")}
                  </p>
                </div>
              </div>
            </div>
          </GlassCard>

          <GlassCard className="flex min-h-[19rem] flex-col p-5 sm:p-6">
            <div className="flex items-start justify-between gap-4">
              <div>
                <p className="text-xs font-semibold uppercase tracking-[0.23em] text-primary">
                  Conversão
                </p>
                <h2 className="mt-3 text-2xl font-semibold tracking-[-0.035em] text-foreground">
                  O próximo passo do funil
                </h2>
              </div>
              <div className="grid size-12 place-items-center rounded-2xl border border-primary/25 bg-primary/10 text-primary">
                <Stethoscope className="size-5" aria-hidden="true" />
              </div>
            </div>

            <p className="mt-4 text-sm leading-6 text-muted-foreground">
              {stats.clinicAccountsMonth.toLocaleString("pt-BR")} conta(s) foram criadas pela IA
              neste mês.
            </p>

            <div className="mt-5">
              <div className="flex items-end justify-between gap-4">
                <div>
                  <p className="text-xs text-muted-foreground">Conversão de resposta</p>
                  <p className="mt-1 text-4xl font-semibold tracking-[-0.06em] text-foreground">
                    {stats.conversionRate}%
                  </p>
                </div>
                <StatusBadge tone="success">Monitorado</StatusBadge>
              </div>
              <div className="mt-4 h-2.5 overflow-hidden rounded-full bg-foreground/[0.09]">
                <div
                  className="h-full rounded-full bg-gradient-to-r from-[#00a5bd] to-[#31c8ce] shadow-[0_0_18px_rgba(49,200,206,0.4)]"
                  style={{ width: `${Math.min(Math.max(stats.conversionRate, 0), 100)}%` }}
                />
              </div>
            </div>

            <div className="mt-auto grid grid-cols-2 gap-3 pt-5">
              <div className="rounded-[1.2rem] border border-border bg-foreground/[0.035] p-4">
                <p className="text-xs text-muted-foreground">Hoje</p>
                <p className="mt-1 text-xl font-semibold tracking-[-0.04em] text-foreground">
                  {stats.clinicAccountsToday.toLocaleString("pt-BR")}
                </p>
              </div>
              <div className="rounded-[1.2rem] border border-border bg-foreground/[0.035] p-4">
                <p className="text-xs text-muted-foreground">No mês</p>
                <p className="mt-1 text-xl font-semibold tracking-[-0.04em] text-foreground">
                  {stats.clinicAccountsMonth.toLocaleString("pt-BR")}
                </p>
              </div>
            </div>
            <Button asChild variant="outline" className="mt-4 w-fit rounded-full px-4">
              <Link to="/reports">
                Ver relatórios
                <ArrowUpRight className="size-4" />
              </Link>
            </Button>
          </GlassCard>
        </section>
      )}

      <section className="space-y-4">
        <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
          <div>
            <p className="text-xs font-semibold uppercase tracking-[0.24em] text-primary">
              Indicadores da operação
            </p>
            <p className="mt-1 text-sm text-muted-foreground">
              Volume, intenção e desempenho acumulados no período atual.
            </p>
          </div>
          <StatusBadge tone="neutral" icon={<Activity className="size-3.5" />}>
            Dados confirmados
          </StatusBadge>
        </div>
        {isContextLoading ? (
          renderLoadingCards(performanceCards.length)
        ) : (
          <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4">
            {performanceCards.map((card) => (
              <MetricCard
                key={card.title}
                label={card.title}
                value={card.value}
                helper={card.helper}
                icon={card.icon}
                tone={card.tone}
                delta={card.delta}
              />
            ))}
          </div>
        )}
      </section>

      {!isContextLoading ? (
        <GlassCard className="overflow-hidden p-0">
          <div className="flex flex-col gap-5 p-6 sm:p-7 lg:flex-row lg:items-center lg:justify-between">
            <div className="flex items-start gap-4">
              <div className="grid size-12 shrink-0 place-items-center rounded-2xl border border-primary/25 bg-primary/10 text-primary">
                <Megaphone className="size-5" aria-hidden="true" />
              </div>
              <div>
                <p className="text-xs font-semibold uppercase tracking-[0.23em] text-primary">
                  Disparos
                </p>
                <h2 className="mt-2 text-xl font-semibold tracking-[-0.025em] text-foreground">
                  {stats.runningBlasts > 0
                    ? "Acompanhe as campanhas que já estão em movimento."
                    : "Organize a próxima campanha com uma cadência segura."}
                </h2>
                <p className="mt-2 max-w-3xl text-sm leading-6 text-muted-foreground">
                  O painel de disparos mostra cada contato confirmado, pendente ou que precisa de
                  revisão manual.
                </p>
              </div>
            </div>
            <Button asChild className="shrink-0 rounded-full px-5">
              <Link to="/blasts">
                Abrir disparos
                <ArrowUpRight className="size-4" />
              </Link>
            </Button>
          </div>
        </GlassCard>
      ) : null}
    </div>
  );
}
