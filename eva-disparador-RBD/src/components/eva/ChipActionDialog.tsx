import { useEffect, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import type { ChipAction, ChipView } from "@/lib/eva/chips-unified";

/** Confirmação de cada ação do chip, em palavras do dono. Nada acontece antes do botão. */
const COPY: Record<
  Exclude<ChipAction, "reconnect">,
  { title: (name: string) => string; body: (days: number) => string; confirm: string }
> = {
  warm: {
    title: (name) => `Aquecer ${name}?`,
    body: (days) =>
      `A Eva coloca este chip para aquecer por ${days} dia(s). Durante o aquecimento o chip não entra no rodízio de venda e nenhuma mensagem dele vira lead. Ao cumprir os dias, a Eva libera o chip para venda.`,
    confirm: "Aquecer",
  },
  release: {
    title: (name) => `Liberar ${name} para venda?`,
    body: () =>
      "A Eva para o aquecimento, se houver, e passa a usar o chip, começando com volume reduzido.",
    confirm: "Liberar para venda",
  },
  retire: {
    title: (name) => `Aposentar ${name}?`,
    body: () =>
      "O chip sai de uso e do aquecimento, e a Eva não o usa mais. O histórico fica guardado. Chip aposentado não volta a trabalhar.",
    confirm: "Aposentar",
  },
  resolve: {
    title: (name) => `Registrar conferência de ${name}`,
    body: () =>
      "O aquecimento não confirmou o estado deste chip e a Eva não tenta de novo sozinha. Confirme com o fornecedor do aquecimento se o chip está aquecendo e registre aqui.",
    confirm: "Está aquecendo",
  },
};

export type ChipActionRequest = { action: ChipAction; view: ChipView } | null;

export function ChipActionDialog({
  request,
  requiredDays,
  busy,
  onCancel,
  onConfirm,
}: {
  request: ChipActionRequest;
  requiredDays: number;
  busy: boolean;
  onCancel: () => void;
  onConfirm: (input: { note: string; inWarmup?: boolean }) => void;
}) {
  const [note, setNote] = useState("");
  useEffect(() => setNote(""), [request]);
  if (!request || request.action === "reconnect") return null;
  const copy = COPY[request.action];
  const isResolve = request.action === "resolve";
  const noteRequired = isResolve;
  const noteMissing = noteRequired && !note.trim();
  return (
    <Dialog open onOpenChange={(open) => !open && onCancel()}>
      <DialogContent className="max-w-md">
        <DialogHeader>
          <DialogTitle>{copy.title(request.view.name)}</DialogTitle>
          <DialogDescription>{copy.body(requiredDays)}</DialogDescription>
        </DialogHeader>
        <div className="space-y-2">
          <Label htmlFor="chip-action-note">
            {isResolve ? "Como foi confirmado" : "Observação (opcional)"}
          </Label>
          <Input
            id="chip-action-note"
            value={note}
            onChange={(event) => setNote(event.target.value)}
            placeholder={isResolve ? "Ex.: confirmado por mensagem às 10h" : "Fica no histórico"}
          />
        </div>
        <DialogFooter className="flex-col gap-2 sm:flex-row">
          <Button variant="outline" onClick={onCancel} disabled={busy}>
            Cancelar
          </Button>
          {isResolve ? (
            <Button
              variant="outline"
              disabled={busy || noteMissing}
              onClick={() => onConfirm({ note, inWarmup: false })}
            >
              Não está aquecendo
            </Button>
          ) : null}
          <Button
            variant={request.action === "retire" ? "destructive" : "default"}
            disabled={busy || noteMissing}
            onClick={() => onConfirm({ note, inWarmup: isResolve ? true : undefined })}
          >
            {copy.confirm}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
