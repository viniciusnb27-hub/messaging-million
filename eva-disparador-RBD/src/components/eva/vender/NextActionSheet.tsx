import { useEffect, useId, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { Loader2 } from "lucide-react";
import { toast } from "sonner";
import { BottomSheet } from "@/components/eva/vender/BottomSheet";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { callEvaV11Command } from "@/lib/eva/v11/api";
import type { EvaSellerFollowupCommandResult } from "@/lib/eva/v11/read-models";
import {
  defaultLocalInputValue,
  nextActionFromLocalInput,
  resolveNextActionPresets,
} from "@/lib/eva/vender/next-action";

export type NextActionSheetProps = {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  empresaId: string;
  lead: { leadId: string; contactName: string } | null;
  /** "done" = acabou de concluir uma ação; "reschedule" = só mudar a data. */
  mode?: "done" | "reschedule";
  onSaved?: (leadId: string, nextActionAt: string) => void;
};

/** Pede a próxima ação em 1 toque (4 presets) ou por data livre. Grava com `eva_seller_set_next_action`. */
export function NextActionSheet({
  open,
  onOpenChange,
  empresaId,
  lead,
  mode = "done",
  onSaved,
}: NextActionSheetProps) {
  const queryClient = useQueryClient();
  const inputId = useId();
  const [custom, setCustom] = useState(() => defaultLocalInputValue());
  const [customError, setCustomError] = useState<string | null>(null);

  useEffect(() => {
    if (open) {
      setCustom(defaultLocalInputValue());
      setCustomError(null);
    }
  }, [open]);

  const mutation = useMutation({
    mutationFn: (nextActionAt: string) =>
      callEvaV11Command<EvaSellerFollowupCommandResult>("eva_seller_set_next_action", {
        p_empresa_id: empresaId,
        p_lead_id: lead?.leadId,
        p_next_action_at: nextActionAt,
        p_reason: mode === "done" ? "ação concluída no Hoje" : "reagendado no Hoje",
      }),
    onSuccess: async (_result, nextActionAt) => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_action_queue"] }),
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_workspace_summary"] }),
        queryClient.invalidateQueries({ queryKey: ["vender-hoje-transfers"] }),
        queryClient.invalidateQueries({ queryKey: ["vender-hoje-agenda"] }),
      ]);
      toast.success("Próxima ação marcada", {
        description: lead
          ? `${lead.contactName} volta para a sua fila na data escolhida.`
          : undefined,
      });
      if (lead) onSaved?.(lead.leadId, nextActionAt);
      onOpenChange(false);
    },
    onError: () => {
      toast.error("Não foi possível marcar a próxima ação", {
        description: "Tente novamente em instantes.",
      });
    },
  });

  const presets = resolveNextActionPresets();
  const busy = mutation.isPending;

  const saveCustom = () => {
    const at = nextActionFromLocalInput(custom);
    if (!at) {
      setCustomError("Escolha uma data e uma hora que ainda não passaram.");
      return;
    }
    setCustomError(null);
    mutation.mutate(at);
  };

  return (
    <BottomSheet
      open={open}
      onOpenChange={onOpenChange}
      title={mode === "done" ? "Feito. Quando falar de novo?" : "Reagendar para quando?"}
      description={
        lead
          ? `Escolha a próxima ação de ${lead.contactName}. Um toque e pronto.`
          : "Escolha a próxima ação."
      }
      footer={
        <Button
          type="button"
          className="bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90"
          disabled={busy || !lead || !custom}
          onClick={saveCustom}
        >
          {busy ? <Loader2 className="mr-2 size-4 animate-spin" aria-hidden="true" /> : null}
          {busy ? "Salvando…" : "Salvar data"}
        </Button>
      }
    >
      <div className="grid grid-cols-2 gap-2">
        {presets.map((preset) => (
          <Button
            key={preset.key}
            type="button"
            variant="outline"
            className="min-h-12"
            disabled={busy || !lead}
            onClick={() => mutation.mutate(preset.at)}
          >
            {preset.label}
          </Button>
        ))}
      </div>

      <div className="mt-5 space-y-2">
        <Label htmlFor={inputId}>Outra data e hora</Label>
        <Input
          id={inputId}
          type="datetime-local"
          value={custom}
          onChange={(event) => setCustom(event.target.value)}
          disabled={busy}
          aria-invalid={customError ? true : undefined}
          aria-describedby={customError ? `${inputId}-erro` : undefined}
          className="min-h-11 bg-eva-v-surface-sunken"
        />
        {customError ? (
          <p id={`${inputId}-erro`} role="alert" className="text-sm text-destructive">
            {customError}
          </p>
        ) : (
          <p className="text-xs text-muted-foreground">Horário de Brasília.</p>
        )}
      </div>
    </BottomSheet>
  );
}
