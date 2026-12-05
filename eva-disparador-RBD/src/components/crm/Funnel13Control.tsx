import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { Layers } from "lucide-react";
import { toast } from "sonner";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { changeFunnel13, fetchFunnel13Status } from "@/lib/eva/funnel-phases";

const shortDate = new Intl.DateTimeFormat("pt-BR", {
  day: "2-digit",
  month: "2-digit",
  timeZone: "America/Sao_Paulo",
});

/** Só a Diretoria: aplica ou desfaz o funil de 13 etapas (o banco confere a permissão e a flag). */
export function Funnel13Control({
  empresaId,
  pipelineId,
  onChanged,
}: {
  empresaId: string | undefined;
  pipelineId: string;
  onChanged: () => void;
}) {
  const queryClient = useQueryClient();
  const [confirming, setConfirming] = useState(false);
  const [busy, setBusy] = useState(false);
  const status = useQuery({
    queryKey: ["crm-funnel13-status", empresaId, pipelineId],
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: () => fetchFunnel13Status(empresaId as string, pipelineId),
  });
  // Sem a leitura (sem permissão ou migration ainda não aplicada), o botão simplesmente não aparece.
  if (!empresaId || !status.data) return null;
  const applied = status.data.applied;
  const parsed = status.data.appliedAt ? new Date(status.data.appliedAt) : null;
  const when = parsed && !Number.isNaN(parsed.getTime()) ? shortDate.format(parsed) : null;
  const label = applied
    ? `Funil de 13 etapas: aplicado${when ? ` em ${when}` : ""}`
    : "Funil de 13 etapas: não aplicado";

  const confirm = async () => {
    if (!empresaId) return;
    setBusy(true);
    try {
      await changeFunnel13(applied ? "revert" : "apply", empresaId, pipelineId);
      toast.success(applied ? "Funil de 13 etapas desfeito." : "Funil de 13 etapas aplicado.");
      await queryClient.invalidateQueries({ queryKey: ["crm-funnel13-status"] });
      onChanged();
    } catch {
      toast.error(
        status.data?.flagOn === false
          ? "O funil de 13 etapas ainda não está ligado nesta empresa."
          : "Não foi possível mudar o funil agora. Nada foi alterado.",
      );
    } finally {
      setBusy(false);
      setConfirming(false);
    }
  };

  return (
    <>
      <div
        className="flex flex-wrap items-center gap-2 rounded-lg border bg-card px-3 py-2 text-sm"
        data-testid="crm-funil13"
      >
        <Layers className="h-4 w-4 text-primary" aria-hidden="true" />
        <span>{label}</span>
        <Button
          size="sm"
          variant={applied ? "outline" : "default"}
          className="min-h-9"
          disabled={busy}
          onClick={() => setConfirming(true)}
          data-testid="crm-funil13-botao"
        >
          {applied ? "Desfazer" : "Aplicar"}
        </Button>
      </div>
      <AlertDialog open={confirming} onOpenChange={(open) => !open && setConfirming(false)}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>
              {applied ? "Desfazer o funil de 13 etapas?" : "Aplicar o funil de 13 etapas?"}
            </AlertDialogTitle>
            <AlertDialogDescription>
              {applied
                ? "Os contatos voltam para as etapas de antes. O banco guarda uma foto da aplicação e nada é apagado."
                : "O funil passa a ter as 13 etapas em 5 fases. O banco guarda uma foto de antes, para desfazer, e nada é apagado."}
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>Cancelar</AlertDialogCancel>
            <AlertDialogAction
              onClick={(event) => {
                event.preventDefault();
                void confirm();
              }}
            >
              {applied ? "Desfazer" : "Aplicar"}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
