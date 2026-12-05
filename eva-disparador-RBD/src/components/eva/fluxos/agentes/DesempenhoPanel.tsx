import { useState } from "react";
import { BarChart3, Ban, CircleDollarSign, MessageCircle, Send, ShoppingBag } from "lucide-react";
import { EmptyState, GlassCard, MetricCard } from "@/components/eva";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { countOrDash, formatCents, type Metrics7d } from "@/lib/eva/agentes-unificados";

export type DesempenhoAgent = { id: string; name: string; metrics: Metrics7d };

/** Desempenho dos últimos 7 dias de um agente: enviadas, respostas, vendas, SAIR e custo. */
export function DesempenhoPanel({ agents }: { agents: DesempenhoAgent[] }) {
  const [chosen, setChosen] = useState<string | null>(null);
  if (agents.length === 0) {
    return (
      <EmptyState
        title="Sem agentes para medir"
        description="Quando houver agentes cadastrados, o desempenho dos últimos 7 dias aparece aqui."
        icon={BarChart3}
      />
    );
  }
  const current = agents.find((a) => a.id === chosen) ?? agents[0];
  const m = current.metrics;
  return (
    <GlassCard className="space-y-4 p-4 sm:p-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <h2 className="text-base font-semibold">Desempenho dos últimos 7 dias</h2>
          <p className="text-xs text-muted-foreground">
            Escolha o agente para ver o que ele enviou, respondeu, vendeu e gastou.
          </p>
        </div>
        <Select value={current.id} onValueChange={setChosen}>
          <SelectTrigger className="w-full sm:w-64" aria-label="Agente">
            <SelectValue />
          </SelectTrigger>
          <SelectContent>
            {agents.map((a) => (
              <SelectItem key={a.id} value={a.id}>
                {a.name}
              </SelectItem>
            ))}
          </SelectContent>
        </Select>
      </div>
      <div
        className="grid grid-cols-1 gap-3 min-[480px]:grid-cols-2 xl:grid-cols-5"
        data-testid="desempenho-metricas"
      >
        <MetricCard label="Enviadas" value={countOrDash(m.enviadas)} icon={Send} tone="info" />
        <MetricCard
          label="Respostas"
          value={countOrDash(m.respostas)}
          icon={MessageCircle}
          tone="info"
        />
        <MetricCard
          label="Vendas"
          value={countOrDash(m.vendas)}
          icon={ShoppingBag}
          tone="success"
        />
        <MetricCard
          label="Pediram SAIR"
          value={countOrDash(m.sair)}
          icon={Ban}
          tone="warning"
          helper="Quem pediu para não receber mais"
        />
        <MetricCard
          label="Custo de IA"
          value={formatCents(m.custoCents)}
          icon={CircleDollarSign}
          tone="neutral"
        />
      </div>
    </GlassCard>
  );
}
