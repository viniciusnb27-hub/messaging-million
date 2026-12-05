import { useState } from "react";
import {
  Activity,
  CircleAlert,
  CircleCheck,
  LockKeyhole,
  PlugZap,
  RefreshCw,
  Save,
  ShieldX,
  Wrench,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { GlassCard, StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaMcpPolicies } from "@/lib/eva/automation-governance";
import { useEvaOrchestraReadiness } from "@/lib/eva/v11/api";
import { EVA_MCP_TOOL_CATALOG } from "@/lib/mcp/catalog";
import { describeError } from "@/lib/eva/conversation-errors";

function Readout({ label, value, detail }: { label: string; value: string; detail?: string }) {
  return (
    <div className="rounded-2xl border border-border/60 bg-background/35 p-4">
      <p className="text-xs font-semibold uppercase tracking-[0.16em] text-muted-foreground">
        {label}
      </p>
      <p className="mt-2 font-semibold text-foreground">{value}</p>
      {detail ? <p className="mt-1 text-xs leading-5 text-muted-foreground">{detail}</p> : null}
    </div>
  );
}

export default function McpControlPlaneV11Page() {
  const runtime = useEvaV11Runtime();
  const policies = useEvaMcpPolicies(runtime.data?.empresaId);
  const orchestra = useEvaOrchestraReadiness(runtime.data?.empresaId);
  const [serverKey, setServerKey] = useState("");
  const [toolName, setToolName] = useState("");
  const [reason, setReason] = useState("");
  const [mode, setMode] = useState<"READ" | "COMMAND_ONLY" | "DENY">("DENY");
  const [piiMode, setPiiMode] = useState<"DENY" | "MINIMIZE">("DENY");

  const save = () => {
    if (!serverKey.trim() || !toolName.trim() || !reason.trim()) return;
    policies.upsert.mutate(
      {
        serverKey: serverKey.trim(),
        toolName: toolName.trim(),
        stateMode: mode,
        piiMode,
        enabled: mode !== "DENY",
        reason: reason.trim(),
      },
      {
        onSuccess: () => {
          setServerKey("");
          setToolName("");
          setReason("");
          setMode("DENY");
          setPiiMode("DENY");
        },
      },
    );
  };

  return (
    <div className="space-y-6">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">MCP Control Plane</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Tools são deny-by-default e capability-scoped. Mutação de estado usa Command Bus; generic
          SQL permanece proibido.
        </p>
      </div>

      <GlassCard className="space-y-5 p-5 sm:p-6">
        <div className="flex flex-col gap-4 sm:flex-row sm:items-start sm:justify-between">
          <div className="flex items-start gap-3">
            <div className="grid size-11 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
              <Activity className="size-5" aria-hidden="true" />
            </div>
            <div>
              <div className="flex flex-wrap items-center gap-2">
                <h2 className="text-lg font-semibold">Saúde real do runtime</h2>
                <StatusBadge
                  tone={orchestra.data?.orchestra.mcpRuntimeEnabled ? "success" : "warning"}
                >
                  {orchestra.data?.orchestra.mcpRuntimeEnabled
                    ? "Ativo"
                    : "Preparado — runtime off"}
                </StatusBadge>
              </div>
              <p className="mt-1 max-w-2xl text-sm leading-6 text-muted-foreground">
                Este painel lê a sessão, a situação da Orquestra e as policies do tenant atual. A
                tela não executa ferramentas: clientes MCP usam o endpoint autenticado.
              </p>
            </div>
          </div>
          <Button
            variant="outline"
            onClick={() => {
              void runtime.refetch();
              void orchestra.refetch();
              void policies.query.refetch();
            }}
            disabled={runtime.isFetching || orchestra.isFetching || policies.query.isFetching}
          >
            <RefreshCw
              className={
                runtime.isFetching || orchestra.isFetching || policies.query.isFetching
                  ? "mr-2 size-4 animate-spin"
                  : "mr-2 size-4"
              }
            />
            Atualizar dados reais
          </Button>
        </div>

        {runtime.isError || orchestra.isError ? (
          <div className="flex gap-3 rounded-2xl border border-warning/25 bg-warning/5 p-4 text-sm">
            <CircleAlert className="mt-0.5 size-4 shrink-0 text-warning" />
            <p className="text-muted-foreground">
              A sessão ou o read model ainda não respondeu. O control plane continua fail-closed;
              nenhum acesso é ampliado sem autenticação e capability.
            </p>
          </div>
        ) : null}

        <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
          <Readout
            label="Tenant observado"
            value={
              runtime.data?.empresaId ? runtime.data.empresaId.slice(0, 8) + "…" : "Não selecionado"
            }
            detail={
              runtime.data?.empresaId
                ? "empresa selecionada na sessão"
                : "selecione uma empresa para ler o Supabase"
            }
          />
          <Readout
            label="Situação"
            value={orchestra.data?.orchestra.mode?.replaceAll("_", " ") ?? "Aguardando leitura"}
            detail={
              orchestra.data?.generatedAt
                ? `observado em ${new Date(orchestra.data.generatedAt).toLocaleString("pt-BR")}`
                : undefined
            }
          />
          <Readout
            label="Policies reais"
            value={String(policies.query.data?.length ?? 0)}
            detail="registros retornados por eva_mcp_control_snapshot"
          />
          <Readout
            label="Efeitos externos"
            value={
              orchestra.data?.orchestra.externalToolsAllowed ? "Bloqueio ausente" : "Bloqueados"
            }
            detail={orchestra.data?.orchestra.networkAllowed ? "rede permitida" : "rede bloqueada"}
          />
        </div>

        <div className="grid gap-5 lg:grid-cols-[minmax(0,1.2fr)_minmax(18rem,0.8fr)]">
          <div>
            <div className="mb-3 flex items-center gap-2">
              <Wrench className="size-4 text-primary" />
              <h3 className="font-semibold">Ferramentas registradas</h3>
              <span className="text-xs text-muted-foreground">
                ({EVA_MCP_TOOL_CATALOG.length} somente leitura)
              </span>
            </div>
            <div className="grid gap-2 sm:grid-cols-2">
              {EVA_MCP_TOOL_CATALOG.map((tool) => (
                <div
                  key={tool.name}
                  className="rounded-2xl border border-border/60 bg-background/30 p-3"
                >
                  <div className="flex items-center justify-between gap-2">
                    <p className="font-mono text-xs font-semibold text-foreground">{tool.name}</p>
                    <StatusBadge tone="success">READ</StatusBadge>
                  </div>
                  <p className="mt-2 text-sm font-medium text-foreground">{tool.title}</p>
                  <p className="mt-1 text-xs leading-5 text-muted-foreground">{tool.description}</p>
                </div>
              ))}
            </div>
          </div>
          <div className="rounded-2xl border border-border/60 bg-background/30 p-4">
            <div className="flex items-center gap-2">
              {orchestra.data?.orchestra.mcpRuntimeEnabled ? (
                <CircleCheck className="size-4 text-success" />
              ) : (
                <LockKeyhole className="size-4 text-warning" />
              )}
              <p className="font-semibold">Acesso do cliente MCP</p>
            </div>
            <p className="mt-3 text-xs leading-5 text-muted-foreground">
              Transporte: <span className="font-mono text-foreground">/mcp</span> · OAuth Supabase ·
              audience <span className="font-mono text-foreground">authenticated</span>
            </p>
            <p className="mt-3 text-xs leading-5 text-muted-foreground">
              Sem sessão autenticada, o endpoint responde 401. Isso é esperado e comprova que a tela
              não está usando chave privilegiada.
            </p>
          </div>
        </div>
      </GlassCard>

      <GlassCard className="space-y-4 p-5">
        <div className="grid gap-3 md:grid-cols-2">
          <Input
            value={serverKey}
            onChange={(event) => setServerKey(event.target.value)}
            placeholder="server_key"
          />
          <Input
            value={toolName}
            onChange={(event) => setToolName(event.target.value)}
            placeholder="tool_name"
          />
          <select
            className="h-10 rounded-md border border-input bg-background px-3 text-sm"
            value={mode}
            onChange={(event) => setMode(event.target.value as typeof mode)}
          >
            <option value="DENY">DENY</option>
            <option value="READ">READ</option>
            <option value="COMMAND_ONLY">COMMAND_ONLY</option>
          </select>
          <select
            className="h-10 rounded-md border border-input bg-background px-3 text-sm"
            value={piiMode}
            onChange={(event) => setPiiMode(event.target.value as typeof piiMode)}
          >
            <option value="DENY">PII DENY</option>
            <option value="MINIMIZE">PII MINIMIZE</option>
          </select>
        </div>
        <Input
          value={reason}
          onChange={(event) => setReason(event.target.value)}
          placeholder="Motivo/decisão da diretoria"
        />
        {policies.upsert.error ? (
          <p className="text-sm text-destructive">
            {describeError(policies.upsert.error, "Falha ao salvar a política.")}
          </p>
        ) : null}
        <div className="flex justify-end">
          <Button
            onClick={save}
            disabled={policies.upsert.isPending || !serverKey || !toolName || !reason}
          >
            <Save className="mr-2 size-4" /> Salvar policy
          </Button>
        </div>
      </GlassCard>

      <div className="grid gap-4 lg:grid-cols-2">
        {(policies.query.data ?? []).map((policy) => (
          <GlassCard key={policy.id} className="p-5">
            <div className="flex items-start justify-between gap-3">
              <div className="flex gap-3">
                <PlugZap className="mt-1 size-5 text-primary" />
                <div>
                  <p className="font-semibold">{policy.server_key}</p>
                  <p className="text-sm text-muted-foreground">{policy.tool_name}</p>
                </div>
              </div>
              <StatusBadge tone={policy.enabled ? "success" : "warning"}>
                {policy.state_mode}
              </StatusBadge>
            </div>
            <div className="mt-4 grid gap-2 text-xs text-muted-foreground sm:grid-cols-2">
              <p>PII: {policy.pii_mode}</p>
              <p>Timeout: {policy.timeout_ms}ms</p>
              <p>Retries: {policy.max_retries}</p>
              <p>Enabled: {policy.enabled ? "sim" : "não"}</p>
            </div>
          </GlassCard>
        ))}
      </div>

      <GlassCard className="flex gap-3 p-5 text-sm text-muted-foreground">
        <ShieldX className="mt-0.5 size-5 shrink-0 text-primary" />
        <p>
          Tools desconhecidas, generic SQL e mutations fora do Command Bus são bloqueadas. Nenhuma
          policy MCP concede acesso a secrets ou amplia tenant/product scope.
        </p>
      </GlassCard>
    </div>
  );
}
