import { useState } from "react";
import { Bot, Network, Plus, ShieldCheck, Wrench } from "lucide-react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { describeError } from "@/lib/eva/conversation-errors";
import { Input } from "@/components/ui/input";
import { GlassCard, PreservedToolsPanel, StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaAgentFactory } from "@/lib/eva/automation-governance";

export default function AgentFactoryV11Page() {
  const runtime = useEvaV11Runtime();
  const factory = useEvaAgentFactory(runtime.data?.empresaId);
  const [agentKey, setAgentKey] = useState("");
  const [name, setName] = useState("");
  const [model, setModel] = useState("");
  const [promptHash, setPromptHash] = useState("");

  const create = () => {
    if (!agentKey.trim() || !name.trim() || !promptHash.trim()) return;
    factory.createVersion.mutate(
      {
        agentKey: agentKey.trim(),
        name: name.trim(),
        modelKey: model.trim() || null,
        promptHash: promptHash.trim(),
        customerFacing: false,
      },
      {
        onSuccess: () => {
          setAgentKey("");
          setName("");
          setModel("");
          setPromptHash("");
        },
      },
    );
  };

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">Automação · Agent Factory</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Registry versionado da EVA. Versões aprovadas nunca são sobrescritas; mudanças criam nova
          versão.
        </p>
      </div>

      <GlassCard className="p-4">
        <div className="flex flex-wrap gap-2">
          <Button asChild variant="secondary">
            <Link to="/agentes/factory">
              <Bot className="mr-2 size-4" />
              Agent Factory
            </Link>
          </Button>
          <Button asChild variant="outline">
            <Link to="/agentes/orquestra">
              <Network className="mr-2 size-4" />
              Orquestra
            </Link>
          </Button>
          <Button asChild variant="outline">
            <Link to="/integracoes/mcp">
              <Wrench className="mr-2 size-4" />
              MCP
            </Link>
          </Button>
          <Button asChild variant="outline">
            <Link to="/integracoes">Integrações</Link>
          </Button>
        </div>
      </GlassCard>

      <GlassCard className="grid gap-3 p-5 lg:grid-cols-4">
        <Input
          value={agentKey}
          onChange={(event) => setAgentKey(event.target.value)}
          placeholder="Ex.: atendente-vendas"
          aria-label="Chave do agente"
        />
        <Input
          value={name}
          onChange={(event) => setName(event.target.value)}
          placeholder="Nome"
          aria-label="Nome do agente"
        />
        <Input
          value={model}
          onChange={(event) => setModel(event.target.value)}
          placeholder="Modelo (opcional)"
          aria-label="Modelo (opcional)"
        />
        <Input
          value={promptHash}
          onChange={(event) => setPromptHash(event.target.value)}
          placeholder="Hash do prompt"
          aria-label="Hash do prompt"
        />
        <div className="lg:col-span-4 flex justify-end">
          <Button
            onClick={create}
            disabled={factory.createVersion.isPending || !agentKey || !name || !promptHash}
          >
            <Plus className="mr-2 size-4" /> Nova versão
          </Button>
        </div>
      </GlassCard>

      {factory.query.isError ? (
        <div role="alert">
          <GlassCard className="p-5 text-sm text-destructive">
            {describeError(
              factory.query.error,
              "Não foi possível carregar os agentes. Confira se você tem acesso a esta empresa e atualize a página.",
            )}
          </GlassCard>
        </div>
      ) : factory.query.isLoading ? (
        <GlassCard className="p-5 text-sm text-muted-foreground">Carregando agentes…</GlassCard>
      ) : factory.query.data.length === 0 ? (
        <GlassCard className="p-5 text-sm text-muted-foreground">
          Nenhum agente registrado ainda. Use o formulário acima para criar a primeira versão.
        </GlassCard>
      ) : null}
      <div className="grid gap-4 lg:grid-cols-2">
        {(factory.query.data ?? []).map((agent) => (
          <GlassCard key={agent.id} className="p-5">
            <div className="flex items-start justify-between gap-3">
              <div className="flex gap-3">
                <Bot className="mt-1 size-5 text-primary" />
                <div>
                  <p className="font-semibold">{agent.name}</p>
                  <p className="text-xs text-muted-foreground">
                    {agent.agent_key} · v{agent.version}
                  </p>
                </div>
              </div>
              <StatusBadge tone={agent.lifecycle_status === "ACTIVE" ? "success" : "info"}>
                {agent.lifecycle_status}
              </StatusBadge>
            </div>
            <div className="mt-4 grid gap-2 text-xs text-muted-foreground sm:grid-cols-2">
              <p>Modelo: {agent.model_key || "N/D"}</p>
              <p>Prompt: {agent.prompt_hash.slice(0, 14)}…</p>
              <p>Customer-facing: {agent.customer_facing ? "sim" : "não"}</p>
              <p>Efeito direto: {agent.customer_effect_allowed ? "sim" : "não"}</p>
            </div>
            <div className="mt-4 flex flex-wrap gap-2">
              {["TESTED", "APPROVED", "SHADOW", "CANARY", "ACTIVE", "RETIRED"].map((status) => (
                <Button
                  key={status}
                  size="sm"
                  variant="outline"
                  onClick={() =>
                    factory.transition.mutate({
                      id: agent.id,
                      status,
                      reason: `Transição ${agent.lifecycle_status} → ${status}`,
                    })
                  }
                  disabled={factory.transition.isPending || agent.lifecycle_status === status}
                >
                  {status}
                </Button>
              ))}
            </div>
          </GlassCard>
        ))}
      </div>
      <GlassCard className="flex gap-3 p-5 text-sm text-muted-foreground">
        <ShieldCheck className="mt-0.5 size-5 shrink-0 text-primary" />
        <p>
          Esta tela não libera nenhum envio ao cliente. A ativação para clientes continua dependente
          do teste controlado e da aprovação humana correspondente.
        </p>
      </GlassCard>
      <PreservedToolsPanel hub="automation" />
    </div>
  );
}
