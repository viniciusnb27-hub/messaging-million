import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Bot, CalendarClock, Copy, Trophy, User } from "lucide-react";
import { GlassCard, StatusBadge, SurfaceHint } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import { formatCents } from "@/lib/eva/seller-sale";
import {
  addAgendaItem,
  closeAgendaItem,
  describeLeadAction,
  fetchActionHistory,
  fetchAgenda,
  fetchQuickReplies,
  fetchTeamRanking,
  saveQuickReply,
  type QuickReply,
} from "@/lib/eva/seller-tools-client";

/**
 * Seller and team tool cards (Trem 47 / F12). Each card hides itself while its flag is off
 * (the database answers enabled=false) and shows a calm message if the read fails.
 */

const formatDateTime = (value: string) =>
  new Date(value).toLocaleString("pt-BR", { dateStyle: "short", timeStyle: "short" });

function CardTitle({ title, hint }: { title: string; hint: string }) {
  return (
    <div>
      <h2 className="text-xl font-semibold text-foreground">{title}</h2>
      <p className="mt-1 text-sm leading-6 text-muted-foreground">{hint}</p>
    </div>
  );
}

function useActionError() {
  return () =>
    toast.error("Não foi possível concluir", { description: "Tente novamente em instantes." });
}

export function QuickRepliesCard({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const onError = useActionError();
  const key = ["seller-tools", "quick-replies", empresaId];
  const query = useQuery({
    queryKey: key,
    queryFn: () => fetchQuickReplies(empresaId),
    staleTime: 60_000,
    retry: false,
  });
  const [editing, setEditing] = useState<QuickReply | null>(null);
  const [creating, setCreating] = useState(false);
  const [title, setTitle] = useState("");
  const [body, setBody] = useState("");
  const save = useMutation({
    mutationFn: () => {
      const data = query.data;
      const teamId = editing ? editing.teamId : (data?.managedTeamIds[0] ?? null);
      return saveQuickReply({
        empresaId,
        id: editing?.id ?? null,
        teamId,
        title,
        body,
        active: editing?.active ?? true,
      });
    },
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: key });
      setEditing(null);
      setCreating(false);
      toast.success("Resposta rápida salva");
    },
    onError,
  });

  const data = query.data;
  if (!data?.enabled) return null;
  const openForm = (reply: QuickReply | null) => {
    setEditing(reply);
    setCreating(true);
    setTitle(reply?.title ?? "");
    setBody(reply?.body ?? "");
  };
  const copy = async (reply: QuickReply) => {
    try {
      await navigator.clipboard.writeText(reply.body);
      toast.success("Texto copiado", { description: "Cole na conversa e ajuste se precisar." });
    } catch {
      toast.error("Não foi possível copiar o texto");
    }
  };

  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <CardTitle
        title="Respostas rápidas"
        hint="Modelos prontos da sua equipe. Copie, cole na conversa e ajuste antes de enviar."
      />
      {data.items.length === 0 ? (
        <SurfaceHint
          title="Nenhum modelo ainda"
          description="O supervisor cadastra os modelos da equipe aqui."
        />
      ) : (
        <ul className="grid gap-2">
          {data.items.map((reply) => (
            <li key={reply.id} className="eva-chip-surface space-y-2 rounded-[1rem] p-4">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <p className="font-semibold text-foreground">{reply.title}</p>
                <div className="flex gap-2">
                  {!reply.active ? <StatusBadge tone="neutral">Inativa</StatusBadge> : null}
                  <Button size="sm" variant="outline" onClick={() => void copy(reply)}>
                    <Copy className="mr-2 h-4 w-4" aria-hidden />
                    Copiar
                  </Button>
                  {data.canEdit && (data.isOwner || reply.teamId) ? (
                    <Button size="sm" variant="ghost" onClick={() => openForm(reply)}>
                      Editar
                    </Button>
                  ) : null}
                </div>
              </div>
              <p className="whitespace-pre-line text-sm text-muted-foreground">{reply.body}</p>
            </li>
          ))}
        </ul>
      )}
      {data.canEdit ? (
        creating ? (
          <form
            className="grid gap-3"
            onSubmit={(event) => {
              event.preventDefault();
              save.mutate();
            }}
          >
            <div className="grid gap-1.5">
              <Label htmlFor="quick-reply-title">Título</Label>
              <Input
                id="quick-reply-title"
                value={title}
                maxLength={80}
                onChange={(event) => setTitle(event.target.value)}
                required
              />
            </div>
            <div className="grid gap-1.5">
              <Label htmlFor="quick-reply-body">Texto</Label>
              <Textarea
                id="quick-reply-body"
                value={body}
                maxLength={2000}
                rows={4}
                onChange={(event) => setBody(event.target.value)}
                required
              />
            </div>
            <div className="flex gap-2">
              <Button type="submit" disabled={save.isPending}>
                Salvar
              </Button>
              <Button type="button" variant="ghost" onClick={() => setCreating(false)}>
                Cancelar
              </Button>
              {editing ? (
                <Button
                  type="button"
                  variant="outline"
                  disabled={save.isPending}
                  onClick={() => {
                    void saveQuickReply({
                      empresaId,
                      id: editing.id,
                      teamId: editing.teamId,
                      title: editing.title,
                      body: editing.body,
                      active: !editing.active,
                    })
                      .then(() => queryClient.invalidateQueries({ queryKey: key }))
                      .then(() => setCreating(false))
                      .catch(onError);
                  }}
                >
                  {editing.active ? "Desativar" : "Reativar"}
                </Button>
              ) : null}
            </div>
          </form>
        ) : (
          <Button variant="outline" onClick={() => openForm(null)}>
            Novo modelo
          </Button>
        )
      ) : null}
    </GlassCard>
  );
}

export function SellerAgendaCard({
  empresaId,
  leads,
}: {
  empresaId: string;
  leads: Array<{ leadId: string; contactName: string }>;
}) {
  const queryClient = useQueryClient();
  const onError = useActionError();
  const key = ["seller-tools", "agenda", empresaId];
  const query = useQuery({
    queryKey: key,
    queryFn: () => fetchAgenda(empresaId),
    refetchInterval: 60_000,
    retry: false,
  });
  const [leadId, setLeadId] = useState("");
  const [dueLocal, setDueLocal] = useState("");
  const [remind, setRemind] = useState("15");
  const [note, setNote] = useState("");
  const add = useMutation({
    mutationFn: () =>
      addAgendaItem({
        empresaId,
        leadId,
        dueAt: new Date(dueLocal).toISOString(),
        remindBeforeMinutes: Number(remind),
        note,
      }),
    onSuccess: async () => {
      await queryClient.invalidateQueries({ queryKey: key });
      setLeadId("");
      setDueLocal("");
      setNote("");
      toast.success("Retorno agendado");
    },
    onError,
  });
  const close = useMutation({
    mutationFn: (input: { id: string; status: "done" | "cancelled" }) =>
      closeAgendaItem(empresaId, input.id, input.status),
    onSuccess: () => queryClient.invalidateQueries({ queryKey: key }),
    onError,
  });

  const data = query.data;
  if (!data?.enabled) return null;

  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <CardTitle
          title="Minha agenda de retornos"
          hint="Combine o retorno com o cliente e a Eva avisa aqui quando chegar a hora."
        />
        {data.reminderDueCount > 0 ? (
          <StatusBadge tone="warning">{data.reminderDueCount} para tratar agora</StatusBadge>
        ) : (
          <StatusBadge tone="success">Em dia</StatusBadge>
        )}
      </div>
      {data.items.length === 0 ? (
        <SurfaceHint
          title="Nenhum retorno marcado"
          description="Escolha um cliente abaixo e marque o dia e a hora do retorno."
        />
      ) : (
        <ul className="grid gap-2">
          {data.items.map((item) => (
            <li
              key={item.id}
              className="eva-chip-surface flex flex-wrap items-center justify-between gap-3 rounded-[1rem] p-4"
            >
              <div className="min-w-0">
                <p className="truncate font-semibold text-foreground">
                  {item.contactName ?? "Cliente"}
                </p>
                <p className="text-xs text-muted-foreground">
                  {formatDateTime(item.dueAt)}
                  {item.note ? ` · ${item.note}` : ""}
                </p>
              </div>
              <div className="flex flex-wrap items-center gap-2">
                {item.overdue ? (
                  <StatusBadge tone="warning">Atrasado</StatusBadge>
                ) : item.reminderDue ? (
                  <StatusBadge tone="info">Hora de ligar</StatusBadge>
                ) : null}
                <Button
                  size="sm"
                  variant="outline"
                  disabled={close.isPending}
                  onClick={() => close.mutate({ id: item.id, status: "done" })}
                >
                  Concluir
                </Button>
                <Button
                  size="sm"
                  variant="ghost"
                  disabled={close.isPending}
                  onClick={() => close.mutate({ id: item.id, status: "cancelled" })}
                >
                  Cancelar
                </Button>
              </div>
            </li>
          ))}
        </ul>
      )}
      {leads.length > 0 ? (
        <form
          className="grid gap-3 sm:grid-cols-2"
          onSubmit={(event) => {
            event.preventDefault();
            if (!leadId || !dueLocal) return;
            add.mutate();
          }}
        >
          <div className="grid gap-1.5">
            <Label htmlFor="agenda-lead">Cliente</Label>
            <select
              id="agenda-lead"
              className="h-11 rounded-md border border-input bg-background px-3 text-sm text-foreground"
              value={leadId}
              onChange={(event) => setLeadId(event.target.value)}
              required
            >
              <option value="">Escolha o cliente</option>
              {leads.map((lead) => (
                <option key={lead.leadId} value={lead.leadId}>
                  {lead.contactName}
                </option>
              ))}
            </select>
          </div>
          <div className="grid gap-1.5">
            <Label htmlFor="agenda-due">Dia e hora do retorno</Label>
            <Input
              id="agenda-due"
              type="datetime-local"
              value={dueLocal}
              onChange={(event) => setDueLocal(event.target.value)}
              required
            />
          </div>
          <div className="grid gap-1.5">
            <Label htmlFor="agenda-remind">Avisar antes</Label>
            <select
              id="agenda-remind"
              className="h-11 rounded-md border border-input bg-background px-3 text-sm text-foreground"
              value={remind}
              onChange={(event) => setRemind(event.target.value)}
            >
              <option value="0">Na hora</option>
              <option value="15">15 minutos antes</option>
              <option value="60">1 hora antes</option>
              <option value="1440">1 dia antes</option>
            </select>
          </div>
          <div className="grid gap-1.5">
            <Label htmlFor="agenda-note">Anotação (opcional)</Label>
            <Input
              id="agenda-note"
              value={note}
              maxLength={500}
              onChange={(event) => setNote(event.target.value)}
            />
          </div>
          <div className="sm:col-span-2">
            <Button type="submit" disabled={add.isPending}>
              <CalendarClock className="mr-2 h-4 w-4" aria-hidden />
              Marcar retorno
            </Button>
          </div>
        </form>
      ) : null}
    </GlassCard>
  );
}

export function TeamRankingCard({ empresaId }: { empresaId: string }) {
  const query = useQuery({
    queryKey: ["seller-tools", "ranking", empresaId],
    queryFn: () => fetchTeamRanking(empresaId),
    staleTime: 60_000,
    retry: false,
  });
  const data = query.data;
  if (!data?.enabled) return null;

  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <div className="flex items-start gap-3">
        <Trophy className="mt-1 h-5 w-5 text-primary" aria-hidden />
        <CardTitle
          title="Ranking da equipe no mês"
          hint={`Quanto cada pessoa já vendeu em relação à meta. Sem meta própria vale a meta padrão de ${formatCents(
            data.defaultGoalCents ?? 500000,
          )}.`}
        />
      </div>
      {data.items.length === 0 ? (
        <SurfaceHint
          title="Equipe sem vendedores ativos"
          description="Quando houver vendedores ativos na equipe, o ranking aparece aqui."
        />
      ) : (
        <ol className="grid gap-2">
          {data.items.map((row) => (
            <li
              key={row.userId}
              className="eva-chip-surface flex flex-wrap items-center justify-between gap-3 rounded-[1rem] p-4"
            >
              <div className="flex min-w-0 items-center gap-3">
                <span className="text-lg font-semibold text-primary">{row.position}º</span>
                <p className="truncate font-semibold text-foreground">
                  {row.name}
                  {row.isMe ? " (você)" : ""}
                </p>
              </div>
              <p className="text-sm text-muted-foreground">
                {formatCents(row.receivedCents)} de {formatCents(row.goalCents)}
                {row.attainmentPercent !== null ? ` · ${row.attainmentPercent}%` : ""}
              </p>
            </li>
          ))}
        </ol>
      )}
    </GlassCard>
  );
}

export function ActionHistoryCard({ empresaId }: { empresaId: string }) {
  const query = useQuery({
    queryKey: ["seller-tools", "history", empresaId],
    queryFn: () => fetchActionHistory(empresaId),
    staleTime: 30_000,
    retry: false,
  });
  const data = query.data;
  if (!data?.enabled) return null;

  return (
    <GlassCard className="space-y-4 p-5 sm:p-6">
      <CardTitle
        title="Quem fez o quê"
        hint="Últimas ações nos clientes da equipe, dos vendedores e da Eva. Só para consulta."
      />
      {data.items.length === 0 ? (
        <SurfaceHint
          title="Nada registrado ainda"
          description="As ações nos clientes aparecem aqui assim que acontecerem."
        />
      ) : (
        <ul className="grid gap-2">
          {data.items.map((item) => (
            <li
              key={item.id}
              className="eva-chip-surface flex flex-wrap items-center justify-between gap-2 rounded-[1rem] p-3 text-sm"
            >
              <span className="flex min-w-0 items-center gap-2 text-foreground">
                {item.actorKind === "eva" ? (
                  <Bot className="h-4 w-4 text-primary" aria-label="Eva" />
                ) : (
                  <User className="h-4 w-4 text-primary" aria-label="Vendedor" />
                )}
                <span className="truncate">
                  <strong>
                    {item.actorKind === "eva" ? "Eva" : (item.actorName ?? "Vendedor")}
                  </strong>{" "}
                  {describeLeadAction(item.action)} · {item.contactName ?? "cliente"}
                </span>
              </span>
              <span className="text-xs text-muted-foreground">
                {formatDateTime(item.createdAt)}
              </span>
            </li>
          ))}
        </ul>
      )}
    </GlassCard>
  );
}
