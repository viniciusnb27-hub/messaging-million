import { PauseCircle, PlayCircle } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  AlertDialogTrigger,
} from "@/components/ui/alert-dialog";
import { useFlowPause } from "@/lib/eva/operacao-f14";

/** Botão "Pausar Flow": pausa todos os Flows publicados da empresa; "Retomar" volta só os que ele pausou. */
export function PausarFlowButton({ empresaId }: { empresaId: string | null }) {
  const { status, pause, resume } = useFlowPause(empresaId);
  const s = status.data;
  if (!empresaId || !s) return null;

  const fail = () => toast.error("Não deu para concluir agora. Tente de novo ou avise o suporte.");

  if (s.paused) {
    return (
      <div className="flex flex-wrap items-center gap-2" data-testid="flow-pausado">
        <span className="text-sm text-warning">
          Flows pausados{s.pausedBy ? ` por ${s.pausedBy}` : ""}
          {s.pausedAt ? ` em ${new Date(s.pausedAt).toLocaleString("pt-BR")}` : ""} · {s.flows}{" "}
          {s.flows === 1 ? "Flow" : "Flows"}
        </span>
        <Button
          type="button"
          variant="outline"
          disabled={resume.isPending}
          onClick={() =>
            resume.mutate(undefined, {
              onSuccess: () => toast.success("Flows retomados."),
              onError: fail,
            })
          }
        >
          <PlayCircle className="size-4" aria-hidden /> Retomar Flows
        </Button>
      </div>
    );
  }
  return (
    <AlertDialog>
      <AlertDialogTrigger asChild>
        <Button
          type="button"
          variant="outline"
          disabled={s.publishedFlows === 0}
          data-testid="pausar-flow"
        >
          <PauseCircle className="size-4" aria-hidden /> Pausar Flow
        </Button>
      </AlertDialogTrigger>
      <AlertDialogContent>
        <AlertDialogHeader>
          <AlertDialogTitle>Pausar todos os Flows?</AlertDialogTitle>
          <AlertDialogDescription>
            {s.publishedFlows}{" "}
            {s.publishedFlows === 1 ? "Flow publicado deixa" : "Flows publicados deixam"} de avançar
            clientes e de mandar mensagens. Ninguém é removido e nada é apagado. Fica registrado
            quem pausou. Para voltar, use Retomar Flows.
          </AlertDialogDescription>
        </AlertDialogHeader>
        <AlertDialogFooter>
          <AlertDialogCancel>Cancelar</AlertDialogCancel>
          <AlertDialogAction
            onClick={() =>
              pause.mutate(null, {
                onSuccess: () => toast.success("Flows pausados."),
                onError: fail,
              })
            }
          >
            Pausar
          </AlertDialogAction>
        </AlertDialogFooter>
      </AlertDialogContent>
    </AlertDialog>
  );
}
