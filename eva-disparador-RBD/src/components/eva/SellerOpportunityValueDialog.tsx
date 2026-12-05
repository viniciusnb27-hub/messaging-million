import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { BadgeDollarSign, Loader2 } from "lucide-react";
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
import { toast } from "sonner";
import { callEvaV11Command } from "@/lib/eva/v11/api";
import { parseMoneyValueInput } from "@/lib/eva/v11/format";
import type {
  EvaSellerActionQueueItem,
  EvaSellerOpportunityValueCommandResult,
} from "@/lib/eva/v11/read-models";

type SellerOpportunityValueDialogProps = {
  empresaId: string;
  item: EvaSellerActionQueueItem;
  canManage: boolean;
};

type OpportunityValueMutationInput = {
  value: number | null;
};

export function SellerOpportunityValueDialog({
  empresaId,
  item,
  canManage,
}: SellerOpportunityValueDialogProps) {
  const [open, setOpen] = useState(false);
  const [valueInput, setValueInput] = useState(() => getInitialValueInput(item.value));
  const queryClient = useQueryClient();

  const mutation = useMutation({
    mutationFn: ({ value }: OpportunityValueMutationInput) =>
      callEvaV11Command<EvaSellerOpportunityValueCommandResult>(
        "eva_seller_set_opportunity_value",
        {
          p_empresa_id: empresaId,
          p_lead_id: item.leadId,
          p_value: value,
        },
      ),
    onSuccess: async (result) => {
      await Promise.all([
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_action_queue"] }),
        queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_seller_workspace_summary"] }),
      ]);
      setOpen(false);
      setValueInput(getInitialValueInput(result.value));
      toast.success(
        result.value === null
          ? "Valor da oportunidade removido"
          : "Valor da oportunidade atualizado",
        {
          description: `${result.contactName} foi atualizado sem alterar etapa, responsável ou status.`,
        },
      );
    },
    onError: (error) => {
      toast.error("Não foi possível atualizar o valor", {
        description: error instanceof Error ? error.message : "Tente novamente.",
      });
    },
  });

  if (!canManage) return null;

  const openDialog = () => {
    setValueInput(getInitialValueInput(item.value));
    setOpen(true);
  };

  const saveValue = () => {
    const value = parseMoneyValueInput(valueInput);
    if (value === null) {
      toast.error("Informe um valor válido em reais", {
        description: "Use no máximo duas casas decimais, por exemplo 1.250,90.",
      });
      return;
    }

    mutation.mutate({ value });
  };

  const clearValue = () => {
    mutation.mutate({ value: null });
  };

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant="outline" onClick={openDialog}>
          <BadgeDollarSign className="mr-2 h-4 w-4" />
          {item.value === null ? "Definir valor" : "Editar valor"}
        </Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Valor da oportunidade de {item.contactName}</DialogTitle>
          <DialogDescription>
            Este valor alimenta o pipeline comercial e usa a auditoria canônica do CRM. A alteração
            não move a oportunidade de etapa, não cria contrato e não executa cobrança.
          </DialogDescription>
        </DialogHeader>

        <label className="grid gap-2 text-sm font-medium text-foreground">
          Valor em reais
          <Input
            type="text"
            inputMode="decimal"
            autoComplete="off"
            value={valueInput}
            onChange={(event) => setValueInput(event.target.value)}
            placeholder="1.250,90"
            disabled={mutation.isPending}
          />
          <span className="text-xs font-normal text-muted-foreground">
            O valor é normalizado para duas casas decimais antes de atualizar o lead.
          </span>
        </label>

        <DialogFooter className="gap-2 sm:gap-0">
          {item.value !== null ? (
            <Button
              type="button"
              variant="ghost"
              onClick={clearValue}
              disabled={mutation.isPending}
            >
              Remover valor
            </Button>
          ) : null}
          <Button
            type="button"
            onClick={saveValue}
            disabled={mutation.isPending || !valueInput.trim()}
          >
            {mutation.isPending ? <Loader2 className="mr-2 h-4 w-4 animate-spin" /> : null}
            Salvar valor
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function getInitialValueInput(value: number | null) {
  if (value === null || !Number.isFinite(value)) return "";
  return value.toFixed(2).replace(".", ",");
}
