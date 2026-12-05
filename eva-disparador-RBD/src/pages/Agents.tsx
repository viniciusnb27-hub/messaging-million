import { useEffect, useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { Bot, Plus } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { EmptyState, GlassCard, PageHeader } from "@/components/eva";
import { AgentCard, type AgentCardData } from "@/components/agents/AgentCard";
import { AgentDetail } from "@/components/agents/AgentDetail";
import { AgentLlmCheck } from "@/components/agents/AgentLlmCheck";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { agentsToShow, AGENTES_EDITOR_NATURAL_FLAG } from "@/lib/eva/agents-natural";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { AgentesUnificados } from "@/components/eva/fluxos/AgentesUnificados";

type ConfigRow = { product_service_description: string | null };
type Row = {
  id: string;
  name: string;
  type: string;
  status: string;
  agent_config: ConfigRow | ConfigRow[] | null;
  agent_devices: { lifecycle: string }[] | null;
};

/**
 * Tela única de Agentes (vendas e atendimento).
 * Lista em cartões; o detalhe abre na mesma rota com ?agente=<id>.
 */
export default function Agents() {
  const [params, setParams] = useSearchParams();
  const selected = params.get("agente");
  const together = params.get("visao") === "todos";
  const [agents, setAgents] = useState<AgentCardData[]>([]);
  const [loading, setLoading] = useState(true);
  const runtime = useEvaV11Runtime();
  // Com a flag, a lista traz também os agentes desligados e aposentados (selo Ligado/Desligado).
  const showAll = hasEvaV11Flag(runtime.data, AGENTES_EDITOR_NATURAL_FLAG);

  const fetchAgents = async () => {
    const { data, error } = await supabase
      .from("agents")
      .select(
        "id, name, type, status, agent_config(product_service_description), agent_devices(lifecycle)",
      )
      .order("created_at", { ascending: true });
    if (error) console.error(error);
    const rows = agentsToShow((data ?? []) as unknown as Row[], showAll).map((a) => {
      const cfg = Array.isArray(a.agent_config) ? a.agent_config[0] : a.agent_config;
      return {
        id: a.id,
        name: a.name,
        type: a.type,
        status: a.status,
        product: cfg?.product_service_description ?? null,
        chips: (a.agent_devices ?? []).filter((d) => d.lifecycle === "active").length,
      };
    });
    setAgents(rows);
    setLoading(false);
  };

  useEffect(() => {
    if (runtime.isLoading) return;
    void fetchAgents();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [runtime.isLoading, showAll]);

  const back = () => {
    setParams({});
    void fetchAgents();
  };

  if (together) {
    return (
      <div className="space-y-6">
        <PageHeader
          eyebrow="Sistema EVA"
          title="Agentes e robôs"
          description="Todos juntos, com o texto de cada um editável."
          actions={
            selected ? undefined : (
              <Button variant="outline" asChild>
                <Link to="/agents">Só os agentes</Link>
              </Button>
            )
          }
        />
        <AgentesUnificados />
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Sistema EVA"
        title="Agentes"
        description="Os agentes que vendem e atendem pelo WhatsApp. Toque em um para editar."
        actions={
          selected ? undefined : (
            <div className="flex flex-wrap gap-2">
              <Button variant="outline" asChild>
                <Link to="/agents?visao=todos">Agentes e robôs juntos</Link>
              </Button>
              <Button asChild>
                <Link to="/agents/new">
                  <Plus className="mr-2 h-4 w-4" />
                  Novo agente
                </Link>
              </Button>
            </div>
          )
        }
      />

      {selected ? (
        <AgentDetail agentId={selected} onBack={back} onChanged={() => void fetchAgents()} />
      ) : loading ? (
        <GlassCard className="flex justify-center py-16">
          <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        </GlassCard>
      ) : agents.length === 0 ? (
        <EmptyState
          title="Nenhum agente ainda"
          description="Crie o primeiro agente para começar a vender e atender."
          icon={Bot}
          action={
            <Button asChild>
              <Link to="/agents/new">
                <Plus className="mr-2 h-4 w-4" />
                Criar agente
              </Link>
            </Button>
          }
        />
      ) : (
        <>
          <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
            {agents.map((agent) => (
              <AgentCard key={agent.id} agent={agent} />
            ))}
          </div>
          <AgentLlmCheck />
        </>
      )}
    </div>
  );
}
