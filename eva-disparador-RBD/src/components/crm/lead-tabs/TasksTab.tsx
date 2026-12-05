import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { supabase } from "@/integrations/supabase/client";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Checkbox } from "@/components/ui/checkbox";
import { Badge } from "@/components/ui/badge";
import { toast } from "sonner";
import { describeRpcError } from "@/lib/eva/conversation-errors";
import { businessDateOnly, isDateBefore } from "@/lib/eva/business-date";
import {
  Loader2,
  Plus,
  Trash2,
  CheckCircle2,
  Repeat,
  Phone,
  MessageCircle,
  Mail,
  CalendarClock,
  ClipboardCheck,
  ListChecks,
  type LucideIcon,
} from "lucide-react";

const ICON_MAP: Record<string, LucideIcon> = {
  CheckCircle2,
  Repeat,
  Phone,
  MessageCircle,
  Mail,
  CalendarClock,
  ClipboardCheck,
  ListChecks,
};

type LeadTask = {
  id: string;
  lead_id: string;
  template_id: string | null;
  title: string;
  icon: string;
  due_date: string | null;
  done: boolean;
  done_at: string | null;
  done_by: string | null;
  created_by: string | null;
  position: number;
  created_at: string;
};

type Props = { leadId: string };

function Icon({ name, className }: { name: string; className?: string }) {
  const IconCmp = ICON_MAP[name] ?? CheckCircle2;
  return <IconCmp className={className} />;
}

export function TasksTab({ leadId }: Props) {
  const [tasks, setTasks] = useState<LeadTask[]>([]);
  const [loading, setLoading] = useState(true);
  const [newTitle, setNewTitle] = useState("");
  const [newDue, setNewDue] = useState("");
  const [creating, setCreating] = useState(false);

  // Cada leitura recebe um número; só a mais recente grava (troca rápida de lead).
  const loadSeq = useRef(0);

  const load = useCallback(async () => {
    const seq = ++loadSeq.current;
    const { data, error } = await supabase
      .from("lead_tasks")
      .select("*")
      .eq("lead_id", leadId)
      .order("position")
      .order("created_at");
    if (seq !== loadSeq.current) return;
    if (error) toast.error(describeRpcError(error, "Não foi possível carregar as tarefas."));
    setTasks((data as LeadTask[]) ?? []);
    setLoading(false);
  }, [leadId]);

  useEffect(() => {
    if (!leadId) return;
    setLoading(true);
    let active = true;
    (async () => {
      const { error } = await supabase.rpc("ensure_lead_tasks", { _lead_id: leadId });
      if (error) console.error("ensure_lead_tasks", error);
      if (active) await load();
    })();
    return () => {
      active = false;
      loadSeq.current++;
    };
  }, [leadId, load]);

  const toggle = async (task: LeadTask) => {
    const done = !task.done;
    const { data: userData } = await supabase.auth.getUser();
    const patch = {
      done,
      done_at: done ? new Date().toISOString() : null,
      done_by: done ? (userData.user?.id ?? null) : null,
    };
    setTasks((prev) => prev.map((t) => (t.id === task.id ? { ...t, ...patch } : t)));
    const { error } = await supabase.from("lead_tasks").update(patch).eq("id", task.id);
    if (error) {
      toast.error(describeRpcError(error, "Não foi possível atualizar a tarefa."));
      load();
    }
  };

  const updateDue = async (task: LeadTask, due: string) => {
    const val = due || null;
    setTasks((prev) => prev.map((t) => (t.id === task.id ? { ...t, due_date: val } : t)));
    const { error } = await supabase.from("lead_tasks").update({ due_date: val }).eq("id", task.id);
    if (error) {
      toast.error(describeRpcError(error, "Não foi possível alterar o prazo da tarefa."));
      load();
    }
  };

  const removeTask = async (task: LeadTask) => {
    if (task.template_id) return; // guard
    const { error } = await supabase.from("lead_tasks").delete().eq("id", task.id);
    if (error) return toast.error(describeRpcError(error, "Não foi possível excluir a tarefa."));
    setTasks((prev) => prev.filter((t) => t.id !== task.id));
  };

  const addAdHoc = async () => {
    if (!newTitle.trim()) return;
    setCreating(true);
    const { data: userData } = await supabase.auth.getUser();
    const maxPos = tasks.reduce((m, t) => Math.max(m, t.position), 0);
    const { data, error } = await supabase
      .from("lead_tasks")
      .insert({
        lead_id: leadId,
        title: newTitle.trim(),
        icon: "ListChecks",
        due_date: newDue || null,
        position: maxPos + 10,
        created_by: userData.user?.id ?? null,
      })
      .select()
      .single();
    setCreating(false);
    if (error) return toast.error(describeRpcError(error, "Não foi possível criar a tarefa."));
    setTasks((prev) => [...prev, data as LeadTask]);
    setNewTitle("");
    setNewDue("");
  };

  const stats = useMemo(() => {
    const done = tasks.filter((t) => t.done).length;
    return `${done} de ${tasks.length} concluídas`;
  }, [tasks]);

  if (loading) {
    return (
      <div className="flex items-center justify-center py-10 text-sm text-muted-foreground">
        <Loader2 className="mr-2 h-4 w-4 animate-spin" />
        Carregando tarefas…
      </div>
    );
  }

  return (
    <div className="space-y-4">
      <div className="flex items-center justify-between">
        <p className="text-sm text-muted-foreground">{stats}</p>
      </div>

      <ul className="space-y-2">
        {tasks.map((task) => {
          const overdue =
            task.due_date && !task.done && isDateBefore(task.due_date, businessDateOnly());
          return (
            <li
              key={task.id}
              className={`flex items-center gap-3 rounded-lg border p-3 transition-colors ${
                task.done ? "bg-muted/50 opacity-70" : "bg-card hover:border-primary/40"
              }`}
            >
              <Checkbox
                checked={task.done}
                onCheckedChange={() => toggle(task)}
                className="h-5 w-5"
              />
              <div className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md bg-primary/10 text-primary">
                <Icon name={task.icon} className="h-4 w-4" />
              </div>
              <div className="min-w-0 flex-1">
                <p className={`text-sm font-medium ${task.done ? "line-through" : ""}`}>
                  {task.title}
                </p>
                <div className="mt-0.5 flex flex-wrap items-center gap-1.5 text-[11px] text-muted-foreground">
                  {task.template_id ? (
                    <Badge
                      variant="outline"
                      className="h-4 border-primary/30 px-1 text-[10px] text-primary/80"
                    >
                      Padrão
                    </Badge>
                  ) : (
                    <Badge variant="outline" className="h-4 px-1 text-[10px]">
                      Personalizada
                    </Badge>
                  )}
                  {task.done && task.done_at && (
                    <span>concluída em {new Date(task.done_at).toLocaleDateString("pt-BR")}</span>
                  )}
                </div>
              </div>
              <Input
                type="date"
                value={task.due_date ?? ""}
                onChange={(e) => updateDue(task, e.target.value)}
                className={`h-8 w-36 text-xs ${overdue ? "border-destructive text-destructive" : ""}`}
              />
              {!task.template_id && (
                <Button
                  variant="ghost"
                  size="icon"
                  className="h-8 w-8 text-muted-foreground hover:text-destructive"
                  onClick={() => removeTask(task)}
                >
                  <Trash2 className="h-3.5 w-3.5" />
                </Button>
              )}
            </li>
          );
        })}
      </ul>

      <div className="rounded-lg border border-dashed p-3">
        <p className="mb-2 text-xs font-medium uppercase tracking-wider text-muted-foreground">
          Nova tarefa deste lead
        </p>
        <div className="flex flex-wrap items-end gap-2">
          <Input
            placeholder="Ex.: Ligar de volta às 15h"
            value={newTitle}
            onChange={(e) => setNewTitle(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") {
                e.preventDefault();
                addAdHoc();
              }
            }}
            className="min-w-[200px] flex-1"
          />
          <Input
            type="date"
            value={newDue}
            onChange={(e) => setNewDue(e.target.value)}
            className="w-40"
          />
          <Button onClick={addAdHoc} disabled={!newTitle.trim() || creating}>
            {creating ? (
              <Loader2 className="mr-1 h-4 w-4 animate-spin" />
            ) : (
              <Plus className="mr-1 h-4 w-4" />
            )}
            Adicionar
          </Button>
        </div>
      </div>
    </div>
  );
}
