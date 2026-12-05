import { useEffect, useMemo, useState } from "react";
import { Link, useParams } from "react-router-dom";
import { BarChart3, CalendarDays, ShieldCheck } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, MetricCard, StatusBadge } from "@/components/eva";
import { supabase } from "@/integrations/supabase/client";

type Summary = Record<string, number>;
type Geography = {
  ddd?: string;
  state?: string;
  macro_region?: string;
  prospected?: number;
  replies?: number;
};
type Snapshot = {
  channel?: "whatsapp" | "email";
  generated_at?: string;
  summary?: Summary;
  by_geography?: Geography[];
};

function amount(value: unknown) {
  const number = Number(value ?? 0);
  return Number.isFinite(number) ? number.toLocaleString("pt-BR") : "0";
}

export default function SharedReportPage() {
  const { token = "" } = useParams();
  const [snapshot, setSnapshot] = useState<Snapshot | null>(null);
  const [status, setStatus] = useState<"loading" | "error" | "ready">("loading");

  useEffect(() => {
    let cancelled = false;
    const load = async () => {
      if (!/^[0-9a-f]{64}$/i.test(token)) {
        setStatus("error");
        return;
      }
      try {
        const { data, error } = await supabase.functions.invoke("report-share", {
          body: { token },
        });
        if (error) throw error;
        if (!cancelled) {
          const next =
            data && typeof data === "object" ? (data as { snapshot?: Snapshot }).snapshot : null;
          setSnapshot(next ?? null);
          setStatus(next ? "ready" : "error");
        }
      } catch (error) {
        console.error("[report-share] load failed", error);
        if (!cancelled) setStatus("error");
      }
    };
    void load();
    return () => {
      cancelled = true;
    };
  }, [token]);

  const metrics = useMemo(() => {
    const summary = snapshot?.summary ?? {};
    return snapshot?.channel === "email"
      ? [
          ["Aceitos", summary.prospected],
          ["Entregues", summary.delivered],
          ["Bounces", summary.bounced],
          ["Sem confirmação", summary.delivery_unknown],
        ]
      : [
          ["Prospectados", summary.prospected],
          ["Respostas", summary.replies],
          ["Taxa de resposta", `${Number(summary.reply_rate ?? 0)}%`],
          ["Contas criadas", summary.clinic_accounts],
        ];
  }, [snapshot]);

  return (
    <main className="eva-page-shell min-h-screen px-5 py-10 sm:px-8">
      <div className="mx-auto max-w-5xl space-y-6">
        <div className="flex flex-wrap items-center justify-between gap-4">
          <div className="flex items-center gap-3">
            <div className="flex size-11 items-center justify-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
              <BarChart3 className="size-5" />
            </div>
            <div>
              <p className="text-xs font-semibold uppercase tracking-[0.18em] text-primary">EVA</p>
              <h1 className="text-xl font-semibold text-foreground">Relatório compartilhado</h1>
            </div>
          </div>
          <StatusBadge tone="info">
            <ShieldCheck className="mr-1 size-3.5" /> Apenas dados agregados
          </StatusBadge>
        </div>

        {status === "loading" ? (
          <GlassCard className="flex justify-center py-20">
            <div className="size-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
          </GlassCard>
        ) : null}
        {status === "error" ? (
          <GlassCard className="space-y-4 p-8">
            <h2 className="text-xl font-semibold">Este compartilhamento não está disponível</h2>
            <p className="text-sm text-muted-foreground">
              O link pode ter expirado ou sido revogado pelo proprietário.
            </p>
            <Button asChild>
              <Link to="/">Ir para EVA</Link>
            </Button>
          </GlassCard>
        ) : null}
        {status === "ready" && snapshot ? (
          <>
            <GlassCard className="p-6 sm:p-8">
              <p className="text-xs font-semibold uppercase tracking-[0.18em] text-primary">
                Visão operacional
              </p>
              <h2 className="mt-2 text-3xl font-semibold tracking-tight text-foreground">
                Resumo de {snapshot.channel === "email" ? "e-mail" : "WhatsApp"}
              </h2>
              <p className="mt-3 flex items-center gap-2 text-sm text-muted-foreground">
                <CalendarDays className="size-4" /> Gerado em{" "}
                {snapshot.generated_at
                  ? new Date(snapshot.generated_at).toLocaleString("pt-BR")
                  : "agora"}
              </p>
            </GlassCard>
            <div className="grid gap-4 sm:grid-cols-2 lg:grid-cols-4">
              {metrics.map(([label, value]) => (
                <MetricCard
                  key={String(label)}
                  label={String(label)}
                  value={typeof value === "string" ? value : amount(value)}
                  helper="Recorte agregado compartilhado."
                  icon={BarChart3}
                  tone="info"
                />
              ))}
            </div>
            <GlassCard className="p-5">
              <h2 className="text-lg font-semibold">Distribuição geográfica</h2>
              <p className="mt-1 text-sm text-muted-foreground">
                Sem contatos individuais, telefones ou mensagens.
              </p>
              <div className="mt-5 space-y-3 sm:hidden">
                {(snapshot.by_geography ?? []).slice(0, 100).map((row, index) => (
                  <div
                    key={`${row.state ?? "na"}-${row.ddd ?? index}`}
                    className="eva-chip-surface grid grid-cols-2 gap-x-4 gap-y-2 rounded-2xl p-4 text-sm"
                  >
                    <span className="text-muted-foreground">Região</span>
                    <span className="text-right font-medium">
                      {row.macro_region ?? "Não identificado"} · {row.state ?? "—"}
                    </span>
                    <span className="text-muted-foreground">DDD</span>
                    <span className="text-right font-medium">{row.ddd ?? "—"}</span>
                    <span className="text-muted-foreground">Volume</span>
                    <span className="text-right font-medium">{amount(row.prospected)}</span>
                    <span className="text-muted-foreground">Respostas</span>
                    <span className="text-right font-medium">{amount(row.replies)}</span>
                  </div>
                ))}
              </div>
              <div className="mt-5 hidden min-w-0 overflow-x-auto sm:block">
                <table className="w-full text-sm">
                  <thead className="border-b border-border text-left text-muted-foreground">
                    <tr>
                      <th className="p-3">Região</th>
                      <th className="p-3 text-right">DDD</th>
                      <th className="p-3 text-right">Volume</th>
                      <th className="p-3 text-right">Respostas</th>
                    </tr>
                  </thead>
                  <tbody>
                    {(snapshot.by_geography ?? []).slice(0, 100).map((row, index) => (
                      <tr
                        key={`${row.state ?? "na"}-${row.ddd ?? index}`}
                        className="border-b border-border/60"
                      >
                        <td className="p-3">
                          {row.macro_region ?? "Não identificado"} · {row.state ?? "—"}
                        </td>
                        <td className="p-3 text-right">{row.ddd ?? "—"}</td>
                        <td className="p-3 text-right">{amount(row.prospected)}</td>
                        <td className="p-3 text-right">{amount(row.replies)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            </GlassCard>
          </>
        ) : null}
      </div>
    </main>
  );
}
