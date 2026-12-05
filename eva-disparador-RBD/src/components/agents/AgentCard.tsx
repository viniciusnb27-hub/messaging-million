import { Link } from "react-router-dom";
import { ArrowUpRight, Smartphone } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  agentFunctionLabel,
  agentStatusLabel,
  chipCountLabel,
  isAgentOn,
  shortText,
} from "@/lib/eva/agents-view";

export type AgentCardData = {
  id: string;
  name: string;
  type: string;
  status: string;
  product: string | null;
  chips: number;
};

export function AgentCard({ agent }: { agent: AgentCardData }) {
  return (
    <Link to={`/agents?agente=${agent.id}`} className="group block h-full" data-testid="agent-card">
      <GlassCard className="flex h-full min-h-40 flex-col p-5 transition group-hover:border-primary/40 group-hover:bg-primary/[0.03]">
        <div className="flex items-start justify-between gap-3">
          <div className="min-w-0">
            <h2 className="truncate text-base font-semibold">{agent.name}</h2>
            <p className="text-sm text-muted-foreground">{agentFunctionLabel(agent.type)}</p>
          </div>
          <ArrowUpRight className="size-4 shrink-0 text-muted-foreground transition group-hover:text-primary" />
        </div>
        <p className="mt-2 flex-1 text-sm leading-6 text-muted-foreground">
          {shortText(agent.product)}
        </p>
        <div className="mt-4 flex flex-wrap items-center gap-2">
          <StatusBadge tone={isAgentOn(agent) ? "success" : "neutral"}>
            {agentStatusLabel(agent)}
          </StatusBadge>
          <span className="inline-flex items-center gap-1 text-xs text-muted-foreground">
            <Smartphone className="size-3.5" />
            {chipCountLabel(agent.chips)}
          </span>
        </div>
      </GlassCard>
    </Link>
  );
}
