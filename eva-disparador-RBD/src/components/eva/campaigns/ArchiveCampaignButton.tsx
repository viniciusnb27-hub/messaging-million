import { useState } from "react";
import { Archive } from "lucide-react";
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
} from "@/components/ui/alert-dialog";
import { archiveCampaign } from "@/lib/eva/campaigns/campaign-actions-client";
import { explainCampaignActionError, type CampaignKind } from "@/lib/eva/campaigns/campaign-home";

/** Arquivar com confirmação: some da lista, nada é apagado. */
export function ArchiveCampaignButton({
  campaignId,
  kind,
  name,
  onArchived,
  compact = false,
}: {
  campaignId: string;
  kind: CampaignKind;
  name: string;
  onArchived?: () => void;
  compact?: boolean;
}) {
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);

  const confirm = async () => {
    setBusy(true);
    try {
      await archiveCampaign({
        campaignId,
        kind,
        reason: "Campanha arquivada pela Diretoria na tela Campanhas",
      });
      toast.success("Campanha arquivada.");
      setOpen(false);
      onArchived?.();
    } catch (error) {
      toast.error(explainCampaignActionError(error));
    } finally {
      setBusy(false);
    }
  };

  return (
    <>
      <Button
        variant="ghost"
        size={compact ? "sm" : "default"}
        className={compact ? "text-muted-foreground" : "w-full text-muted-foreground sm:w-auto"}
        onClick={(event) => {
          event.preventDefault();
          event.stopPropagation();
          setOpen(true);
        }}
        aria-label={`Arquivar ${name}`}
      >
        <Archive className="mr-2 h-4 w-4" aria-hidden /> Arquivar
      </Button>
      <AlertDialog open={open} onOpenChange={setOpen}>
        <AlertDialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <AlertDialogHeader>
            <AlertDialogTitle>Arquivar “{name}”?</AlertDialogTitle>
            <AlertDialogDescription>
              Ela sai da lista e não envia mais nada. Nada é apagado: contatos, mensagens enviadas e
              quem pediu para não receber continuam guardados.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter className="gap-2">
            <AlertDialogCancel disabled={busy}>Cancelar</AlertDialogCancel>
            <AlertDialogAction
              disabled={busy}
              onClick={(event) => {
                event.preventDefault();
                void confirm();
              }}
            >
              {busy ? "Arquivando…" : "Arquivar campanha"}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </>
  );
}
