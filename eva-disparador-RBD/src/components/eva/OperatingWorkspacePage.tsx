import { useMemo, useState } from "react";
import { Activity, CircleAlert, Plus, RefreshCcw, Save } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useEvaCommand, useEvaOperatingWorkspace } from "@/lib/eva/operating-core";
import { toast } from "sonner";
import { parseMoneyToCents } from "@/lib/eva/revenda-share-view";
import { describeError } from "@/lib/eva/conversation-errors";

// Os botões de registrar ficam desligados por decisão do dono (26/10); a leitura continua.
const SHOW_CREATE = false;

export type OperatingWorkspaceConfig = {
  workspace: string;
  title: string;
  description: string;
  createCommandType?: string;
  aggregateType?: string;
  createLabel?: string;
  defaultStatus?: string;
  supportsAmount?: boolean;
  supportsDueDate?: boolean;
  emptyMessage?: string;
};

function money(cents?: number | null) {
  if (cents == null) return "—";
  return (cents / 100).toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}

function date(value?: string | null) {
  if (!value) return "—";
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? value : parsed.toLocaleString("pt-BR");
}

function toneFor(status: string) {
  const normalized = status.toUpperCase();
  if (["ACTIVE", "DONE", "RESOLVED", "RECONCILED", "READY", "SUCCEEDED"].includes(normalized)) {
    return "success" as const;
  }
  if (["BLOCKED", "FAILED", "CRITICAL", "STOP_REQUIRED", "DISPUTED"].includes(normalized)) {
    return "danger" as const;
  }
  if (["PENDING", "OPEN", "WARNING", "IN_PROGRESS", "UNKNOWN"].includes(normalized)) {
    return "warning" as const;
  }
  return "info" as const;
}

export function OperatingWorkspacePage({ config }: { config: OperatingWorkspaceConfig }) {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const workspace = useEvaOperatingWorkspace(empresaId, config.workspace);
  const command = useEvaCommand(empresaId, config.workspace);
  const [creating, setCreating] = useState(false);
  const [title, setTitle] = useState("");
  const [status, setStatus] = useState(config.defaultStatus ?? "OPEN");
  const [amount, setAmount] = useState("");
  const [dueAt, setDueAt] = useState("");
  const [notes, setNotes] = useState("");

  const records = workspace.data?.records ?? [];
  const actions = workspace.data?.actions ?? [];
  const events = workspace.data?.events ?? [];
  const stats = useMemo(() => {
    const open = records.filter(
      (record) =>
        !["DONE", "CLOSED", "RESOLVED", "RECONCILED"].includes(record.status.toUpperCase()),
    ).length;
    const due = records.filter(
      (record) => record.due_at && new Date(record.due_at).getTime() < Date.now(),
    ).length;
    return { total: records.length, open, due, actions: actions.length };
  }, [records, actions]);

  const createRecord = () => {
    if (!config.createCommandType || !title.trim()) return;
    const amountCents = amount.trim() ? parseMoneyToCents(amount) : null;
    if (amount.trim() && amountCents === null) {
      toast.error("Valor inválido. Use o formato 1.500,00.");
      return;
    }
    command.mutate(
      {
        commandType: config.createCommandType,
        aggregateType: config.aggregateType ?? config.workspace,
        title: title.trim(),
        status,
        amountCents,
        dueAt: dueAt ? new Date(dueAt).toISOString() : null,
        metadata: { notes: notes.trim() || null, source: "EVA_OPERATING_WORKSPACE" },
      },
      {
        onSuccess: () => {
          setTitle("");
          setAmount("");
          setDueAt("");
          setNotes("");
          setCreating(false);
        },
      },
    );
  };

  return (
    <div className="space-y-6">
      <div className="flex flex-wrap items-start justify-between gap-4">
        <div>
          <h1 className="text-2xl font-semibold tracking-tight">{config.title}</h1>
          <p className="mt-1 max-w-3xl text-sm leading-6 text-muted-foreground">
            {config.description}
          </p>
          <p className="mt-2 text-xs text-muted-foreground">
            Somente leitura: esta tela não registra nem libera nada.
          </p>
        </div>
        <div className="flex gap-2">
          <Button
            variant="outline"
            onClick={() => workspace.refetch()}
            disabled={workspace.isFetching}
          >
            <RefreshCcw className="mr-2 size-4" />
            Atualizar
          </Button>
          {/* Decisão do dono de 26/10 (item 14): sem botões "Registrar…" (nunca houve registro). */}
          {config.createCommandType && SHOW_CREATE ? (
            <Button onClick={() => setCreating((value) => !value)}>
              <Plus className="mr-2 size-4" />
              {config.createLabel ?? "Novo registro"}
            </Button>
          ) : null}
        </div>
      </div>

      <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
        {[
          ["Registros", stats.total],
          ["Em aberto", stats.open],
          ["Atrasados", stats.due],
          ["Ações", stats.actions],
        ].map(([label, value]) => (
          <GlassCard key={String(label)} className="p-4">
            <p className="text-xs text-muted-foreground">{label}</p>
            <p className="mt-2 text-2xl font-semibold">{value}</p>
          </GlassCard>
        ))}
      </div>

      {creating && config.createCommandType ? (
        <GlassCard className="space-y-4 p-5">
          <div>
            <h2 className="font-semibold">{config.createLabel ?? "Novo registro"}</h2>
            <p className="text-xs text-muted-foreground">
              A gravação usa RPC do Command Bus. Se a regra exigir maker-checker, o command fica
              pendente de aprovação.
            </p>
          </div>
          <div className="grid gap-3 md:grid-cols-2">
            <Input
              value={title}
              onChange={(event) => setTitle(event.target.value)}
              placeholder="Título"
            />
            <Input
              value={status}
              onChange={(event) => setStatus(event.target.value)}
              placeholder="Status"
            />
            {config.supportsAmount ? (
              <Input
                value={amount}
                onChange={(event) => setAmount(event.target.value)}
                inputMode="decimal"
                placeholder="Valor em R$"
              />
            ) : null}
            {config.supportsDueDate ? (
              <Input
                value={dueAt}
                onChange={(event) => setDueAt(event.target.value)}
                type="datetime-local"
              />
            ) : null}
          </div>
          <Textarea
            value={notes}
            onChange={(event) => setNotes(event.target.value)}
            placeholder="Notas, fonte, contexto ou próximos passos"
          />
          {command.error ? (
            <div className="flex gap-2 rounded-xl border border-destructive/30 p-3 text-sm text-destructive">
              <CircleAlert className="mt-0.5 size-4 shrink-0" />
              {describeError(command.error, "Falha ao enviar o comando.")}
            </div>
          ) : null}
          <div className="flex justify-end">
            <Button onClick={createRecord} disabled={command.isPending || !title.trim()}>
              <Save className="mr-2 size-4" />
              Enviar command
            </Button>
          </div>
        </GlassCard>
      ) : null}

      {workspace.error ? (
        <GlassCard className="p-5">
          <p className="font-medium text-destructive">Não foi possível carregar o workspace.</p>
          <p className="mt-1 text-sm text-muted-foreground">
            {describeError(workspace.error, "Erro desconhecido.")}
          </p>
        </GlassCard>
      ) : null}

      <div className="grid gap-5 xl:grid-cols-[minmax(0,1.5fr)_minmax(20rem,0.7fr)]">
        <GlassCard className="overflow-hidden p-0">
          <div className="flex items-center justify-between border-b border-border/70 px-5 py-4">
            <div className="flex items-center gap-2">
              <Activity className="size-4 text-primary" />
              <h2 className="font-semibold">Operação</h2>
            </div>
            <span className="text-xs text-muted-foreground">{workspace.data?.domain ?? "—"}</span>
          </div>
          {records.length ? (
            <div className="divide-y divide-border/60">
              {records.map((record) => (
                <div
                  key={record.id}
                  className="grid gap-3 px-5 py-4 md:grid-cols-[minmax(0,1fr)_auto]"
                >
                  <div>
                    <div className="flex flex-wrap items-center gap-2">
                      <p className="font-medium">{record.title}</p>
                      <StatusBadge tone={toneFor(record.status)}>{record.status}</StatusBadge>
                    </div>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {record.record_type} · v{record.version} · atualizado{" "}
                      {date(record.updated_at)}
                    </p>
                    {record.metadata?.notes ? (
                      <p className="mt-2 text-sm text-muted-foreground">
                        {String(record.metadata.notes)}
                      </p>
                    ) : null}
                  </div>
                  <div className="text-right text-sm">
                    {record.amount_cents != null ? (
                      <p className="font-medium">{money(record.amount_cents)}</p>
                    ) : null}
                    {record.due_at ? (
                      <p className="text-xs text-muted-foreground">Prazo {date(record.due_at)}</p>
                    ) : null}
                  </div>
                </div>
              ))}
            </div>
          ) : (
            <div className="p-8 text-center text-sm text-muted-foreground">
              {config.emptyMessage ?? "Nenhum registro neste contexto ainda."}
            </div>
          )}
        </GlassCard>

        <div className="space-y-5">
          <GlassCard className="p-5">
            <h2 className="font-semibold">Action Center</h2>
            <div className="mt-3 space-y-2">
              {actions.length ? (
                actions.slice(0, 8).map((action) => (
                  <div key={action.id} className="rounded-xl border border-border/70 p-3">
                    <div className="flex items-start justify-between gap-2">
                      <p className="text-sm font-medium">{action.title}</p>
                      <StatusBadge tone={toneFor(action.priority)}>{action.priority}</StatusBadge>
                    </div>
                    <p className="mt-1 text-xs text-muted-foreground">
                      {action.status}
                      {action.due_at ? ` · ${date(action.due_at)}` : ""}
                    </p>
                  </div>
                ))
              ) : (
                <p className="text-sm text-muted-foreground">Nenhuma ação pendente.</p>
              )}
            </div>
          </GlassCard>

          <GlassCard className="p-5">
            <h2 className="font-semibold">Histórico</h2>
            <div className="mt-3 space-y-3">
              {events.length ? (
                events.slice(0, 8).map((event) => (
                  <div key={event.id} className="border-l-2 border-border pl-3">
                    <p className="text-sm font-medium">{event.event_type}</p>
                    <p className="text-xs text-muted-foreground">
                      {event.reason_code ?? "sem reason code"} · {date(event.occurred_at)}
                    </p>
                  </div>
                ))
              ) : (
                <p className="text-sm text-muted-foreground">Nenhum evento registrado.</p>
              )}
            </div>
          </GlassCard>
        </div>
      </div>
    </div>
  );
}
