import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { CalendarClock, Loader2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import { callEvaV11Command } from "@/lib/eva/v11/api";
import type {
  EvaSellerActionQueueItem,
  EvaSellerFollowupCommandResult,
} from "@/lib/eva/v11/read-models";

type SellerFollowupDialogProps = {
  empresaId: string;
  item: EvaSellerActionQueueItem;
  canManage: boolean;
};

type FollowupMutationInput = {
  nextActionAt: string | null;
  reason: string | null;
};

export function SellerFollowupDialog({ empresaId, item, canManage }: SellerFollowupDialogProps) {
  const [open, setOpen] = useState(false);
  const [nextActionLocal, setNextActionLocal] = useState(() =>
    getInitialLocalValue(item.nextActionAt),
  );
  const [reason, setReason] = useState("");
  const queryClient = useQueryClient();

  const mutation = useMutation({
    mutationFn: ({ nextActionAt, reason: mutationReason }: FollowupMutationInput) =>
      callEvaV11Command<EvaSellerFollowupCommandResult>("eva_seller_set_next_action", {
        p_empresa_id: empresaId,
        p_lead_id: item.leadId,
        p_next_action_at: nextActionAt,
        p_reason: mutationReason,
      }),
    onSuccess: async (result) => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_action_queue"] }),
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_workspace_summary"] }),
      ]);
      setOpen(false);
      setReason("");
      setNextActionLocal(getInitialLocalValue(result.nextActionAt));
      toast.success(result.nextActionAt ? "Próxima ação atualizada" : "Follow-up concluído", {
        description: result.nextActionAt
          ? `${result.contactName} voltou para a fila com o novo horário.`
          : `${result.contactName} ficou sem uma próxima ação pendente.`,
      });
    },
    onError: (error) => {
      toast.error("Não foi possível atualizar o follow-up", {
        description: error instanceof Error ? error.message : "Tente novamente.",
      });
    },
  });

  if (!canManage) return null;

  const openDialog = () => {
    setNextActionLocal(getInitialLocalValue(item.nextActionAt));
    setReason("");
    setOpen(true);
  };

  const saveSchedule = () => {
    const nextAction = new Date(nextActionLocal);
    if (!nextActionLocal || !Number.isFinite(nextAction.getTime())) {
      toast.error("Informe uma data e horário válidos");
      return;
    }

    mutation.mutate({
      nextActionAt: nextAction.toISOString(),
      reason: reason.trim() || null,
    });
  };

  const clearSchedule = () => {
    mutation.mutate({
      nextActionAt: null,
      reason: reason.trim() || "follow-up concluído no Meu Dia",
    });
  };

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant="outline" onClick={openDialog}>
          <CalendarClock className="mr-2 h-4 w-4" />
          {item.nextActionAt ? "Reagendar" : "Agendar"}
        </Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Próxima ação de {item.contactName}</DialogTitle>
          <DialogDescription>
            Altere somente o horário do próximo follow-up. Etapa, responsável e status do lead não
            são modificados por este comando.
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-4">
          <label className="grid gap-2 text-sm font-medium text-foreground">
            Data e horário
            <Input
              type="datetime-local"
              value={nextActionLocal}
              min={toDateTimeLocal(new Date(Date.now() + 5 * 60 * 1000))}
              onChange={(event) => setNextActionLocal(event.target.value)}
              disabled={mutation.isPending}
            />
          </label>

          <label className="grid gap-2 text-sm font-medium text-foreground">
            Motivo ou contexto
            <Textarea
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              placeholder="Ex.: cliente pediu retorno após reunião"
              maxLength={500}
              disabled={mutation.isPending}
            />
            <span className="text-xs font-normal text-muted-foreground">
              Opcional. Quando informado, o contexto é registrado no evento de auditoria do CRM.
            </span>
          </label>
        </div>

        <DialogFooter className="gap-2 sm:gap-0">
          {item.nextActionAt ? (
            <Button
              type="button"
              variant="ghost"
              onClick={clearSchedule}
              disabled={mutation.isPending}
            >
              Concluir follow-up
            </Button>
          ) : null}
          <Button
            type="button"
            onClick={saveSchedule}
            disabled={mutation.isPending || !nextActionLocal}
          >
            {mutation.isPending ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : null}
            Salvar próxima ação
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function getInitialLocalValue(nextActionAt: string | null) {
  const date = nextActionAt ? new Date(nextActionAt) : new Date(Date.now() + 60 * 60 * 1000);
  if (!Number.isFinite(date.getTime()))
    return toDateTimeLocal(new Date(Date.now() + 60 * 60 * 1000));
  return toDateTimeLocal(date);
}

function toDateTimeLocal(date: Date) {
  const local = new Date(date.getTime() - date.getTimezoneOffset() * 60_000);
  return local.toISOString().slice(0, 16);
}
