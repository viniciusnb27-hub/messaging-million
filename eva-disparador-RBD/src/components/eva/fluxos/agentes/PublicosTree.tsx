import { useState } from "react";
import { toast } from "sonner";
import { GitBranch, Pencil, Plus, Power } from "lucide-react";
import { Button } from "@/components/ui/button";
import { EmptyState, ErrorState, GlassCard, StatusBadge } from "@/components/eva";
import {
  agentLine,
  buildTree,
  cnaeLabel,
  configurePublico,
  flattenTree,
  porteLabel,
  publicosErrorText,
  type Publico,
  type PublicosOverview,
} from "@/lib/eva/publicos";
import { PublicoEditor, type AgentChoice } from "./PublicoEditor";

/**
 * Árvore de públicos da seção Venda. Cada linha mostra o agente do público ou "herda de …".
 * C-level cria, edita e desliga; com a flag OFF ou sem ser C-level fica só leitura.
 */
export function PublicosTree({
  empresaId,
  data,
  loading,
  failed,
  canEdit,
  agents,
  onRetry,
  onChanged,
  onOpenAgent,
}: {
  empresaId: string;
  data: PublicosOverview | null;
  loading: boolean;
  failed: boolean;
  canEdit: boolean;
  agents: AgentChoice[];
  onRetry: () => void;
  onChanged: () => void;
  onOpenAgent: (id: string) => void;
}) {
  const [editing, setEditing] = useState<Publico | "novo" | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);

  if (loading) {
    return (
      <GlassCard className="flex justify-center py-10" data-testid="publicos-carregando">
        <div className="h-6 w-6 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </GlassCard>
    );
  }
  if (failed || !data) {
    return (
      <ErrorState
        title="Não foi possível ler os públicos"
        description="Os agentes continuam abertos para edição. Tente carregar a árvore de novo."
        actions={[{ label: "Tentar de novo", onClick: onRetry }]}
      />
    );
  }

  const vendas = data.publicos.filter((p) => p.papel === "venda");
  const byId = new Map(data.publicos.map((p) => [p.id, p]));
  const rows = flattenTree(buildTree(vendas));
  const editable = canEdit && data.flagEnabled;

  const disable = async (p: Publico) => {
    setBusyId(p.id);
    try {
      await configurePublico(empresaId, "disable", { id: p.id }, "Público desligado na tela");
      toast.success(`${p.nome} desligado.`);
      onChanged();
    } catch (e) {
      toast.error(publicosErrorText(e));
    } finally {
      setBusyId(null);
    }
  };

  return (
    <div className="space-y-3" data-testid="publicos-arvore">
      {!data.flagEnabled ? (
        <p
          className="rounded-xl border border-border/60 bg-muted/40 p-3 text-sm text-muted-foreground"
          data-testid="publicos-flag-off"
        >
          Os públicos ainda não escolhem o agente: o recurso está desligado. A árvore abaixo é só
          para consulta.
        </p>
      ) : null}
      {editable ? (
        <div className="flex justify-end">
          <Button size="sm" onClick={() => setEditing("novo")}>
            <Plus className="mr-1.5 size-4" /> Novo público
          </Button>
        </div>
      ) : null}
      {rows.length === 0 ? (
        <EmptyState
          title="Nenhum público cadastrado"
          description="Cadastre públicos por porte e CNAE para a EVA escolher o agente de venda certo."
          icon={GitBranch}
        />
      ) : (
        <GlassCard className="divide-y divide-border/50 p-0">
          {rows.map(({ publico: p, depth }) => (
            <div
              key={p.id}
              className="flex flex-col gap-2 p-3 sm:flex-row sm:items-center sm:justify-between sm:p-4"
              style={{ paddingLeft: `calc(0.75rem + ${Math.min(depth, 4)} * 1rem)` }}
              data-testid="publico-linha"
            >
              <div className="min-w-0">
                <p className="truncate text-sm font-medium">
                  {depth > 0 ? "↳ " : ""}
                  {p.nome}
                </p>
                <p className="text-xs text-muted-foreground">
                  {porteLabel(p.porte)} · {cnaeLabel(p.cnaePrefixes)}
                </p>
              </div>
              <div className="flex flex-wrap items-center gap-2">
                {p.ativo && p.agentId ? (
                  <Button
                    variant="link"
                    size="sm"
                    className="h-auto p-0"
                    onClick={() => onOpenAgent(p.agentId as string)}
                  >
                    {agentLine(p, byId)}
                  </Button>
                ) : (
                  <StatusBadge tone={p.ativo && p.resolvedAgentName ? "info" : "neutral"}>
                    {agentLine(p, byId)}
                  </StatusBadge>
                )}
                {editable ? (
                  <>
                    <Button
                      variant="ghost"
                      size="icon"
                      aria-label={`Editar ${p.nome}`}
                      onClick={() => setEditing(p)}
                    >
                      <Pencil className="size-4" />
                    </Button>
                    {p.ativo ? (
                      <Button
                        variant="ghost"
                        size="icon"
                        aria-label={`Desligar ${p.nome}`}
                        disabled={busyId === p.id}
                        onClick={() => void disable(p)}
                      >
                        <Power className="size-4" />
                      </Button>
                    ) : null}
                  </>
                ) : null}
              </div>
            </div>
          ))}
        </GlassCard>
      )}
      {editing ? (
        <PublicoEditor
          empresaId={empresaId}
          publico={editing === "novo" ? null : editing}
          publicos={vendas}
          agents={agents}
          onClose={() => setEditing(null)}
          onSaved={() => {
            setEditing(null);
            onChanged();
          }}
        />
      ) : null}
    </div>
  );
}
