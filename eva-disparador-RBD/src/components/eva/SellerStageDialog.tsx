import { useEffect, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { Loader2, Milestone } from "lucide-react";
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
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { toast } from "sonner";
import { callEvaV11Command, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import type {
  EvaSellerActionQueueItem,
  EvaSellerStageCommandResult,
  EvaSellerStageOptions,
} from "@/lib/eva/v11/read-models";

type SellerStageDialogProps = {
  empresaId: string;
  item: EvaSellerActionQueueItem;
  canManage: boolean;
};

export function SellerStageDialog({ empresaId, item, canManage }: SellerStageDialogProps) {
  const [open, setOpen] = useState(false);
  const [stageId, setStageId] = useState(item.stage.id ?? "");
  const queryClient = useQueryClient();
  const options = useEvaV11ReadModel<EvaSellerStageOptions>({
    name: "eva_seller_stage_options",
    args: { p_empresa_id: empresaId, p_lead_id: item.leadId },
    enabled: open && canManage,
    staleTime: 30_000,
    queryOptions: { retry: false },
  });

  useEffect(() => {
    if (options.data?.currentStageId) setStageId(options.data.currentStageId);
  }, [options.data?.currentStageId]);

  const mutation = useMutation({
    mutationFn: (targetStageId: string) =>
      callEvaV11Command<EvaSellerStageCommandResult>("eva_seller_set_stage", {
        p_empresa_id: empresaId,
        p_lead_id: item.leadId,
        p_stage_id: targetStageId,
      }),
    onSuccess: async (result) => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_action_queue"] }),
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_workspace_summary"] }),
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_stage_options"] }),
      ]);
      setOpen(false);
      setStageId(result.stageId);
      toast.success("Etapa da oportunidade atualizada", {
        description: `${result.contactName} agora está em ${result.stageName}.`,
      });
    },
    onError: (error) => {
      toast.error("Não foi possível mover a oportunidade", {
        description: error instanceof Error ? error.message : "Tente novamente.",
      });
    },
  });

  if (!canManage) return null;

  const openDialog = () => {
    setStageId(item.stage.id ?? "");
    setOpen(true);
  };

  const currentStageId = options.data?.currentStageId ?? item.stage.id;
  const unchanged = Boolean(currentStageId && stageId === currentStageId);

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant="outline" onClick={openDialog}>
          <Milestone className="mr-2 h-4 w-4" />
          Mudar etapa
        </Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Etapa de {item.contactName}</DialogTitle>
          <DialogDescription>
            Escolha uma etapa do mesmo pipeline. Este comando altera somente a etapa do lead e usa a
            auditoria canônica do CRM; responsável, status, valor e follow-up permanecem intactos.
          </DialogDescription>
        </DialogHeader>

        {options.isLoading ? (
          <div className="flex items-center gap-2 py-4 text-sm text-muted-foreground">
            <Loader2 className="h-4 w-4 animate-spin" />
            Carregando etapas permitidas…
          </div>
        ) : options.isError ? (
          <p className="py-4 text-sm text-destructive">
            Não foi possível carregar as etapas deste pipeline.
          </p>
        ) : options.data ? (
          <label className="grid gap-2 text-sm font-medium text-foreground">
            Etapa
            <Select value={stageId} onValueChange={setStageId} disabled={mutation.isPending}>
              <SelectTrigger>
                <SelectValue placeholder="Selecione uma etapa" />
              </SelectTrigger>
              <SelectContent>
                {options.data.stages.map((stage) => (
                  <SelectItem key={stage.id} value={stage.id}>
                    <span className="flex items-center gap-2">
                      <span
                        aria-hidden="true"
                        className="h-2.5 w-2.5 rounded-full border border-border/60"
                        style={{ backgroundColor: stage.color }}
                      />
                      {stage.name}
                    </span>
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <span className="text-xs font-normal text-muted-foreground">
              Nenhuma automação de ganho, perda, contrato ou cobrança é disparada por esta ação.
            </span>
          </label>
        ) : null}

        <DialogFooter>
          <Button
            type="button"
            onClick={() => mutation.mutate(stageId)}
            disabled={
              mutation.isPending || options.isLoading || options.isError || !stageId || unchanged
            }
          >
            {mutation.isPending ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : null}
            Salvar etapa
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
