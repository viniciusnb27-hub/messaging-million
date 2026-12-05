import { Loader2 } from "lucide-react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { StatusBadge } from "@/components/eva/primitives";
import type { FluxoModelo } from "@/lib/eva/fluxos/types";

/**
 * Vitrine dos modelos prontos. "Usar modelo" cria uma cópia em RASCUNHO, já com as travas do
 * modelo (só WhatsApp validado, horário, SAIR). Nada é publicado nem liga sozinho.
 */
export function FluxoGaleriaModelos({
  open,
  onOpenChange,
  modelos,
  carregando,
  erro,
  usando,
  onUsar,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  modelos: FluxoModelo[];
  carregando: boolean;
  erro: boolean;
  /** Chave do modelo que está sendo copiado agora. */
  usando: string | null;
  onUsar: (modelo: FluxoModelo) => void;
}) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent
        className="max-h-[90vh] overflow-y-auto sm:max-w-4xl"
        data-testid="fluxo-galeria"
      >
        <DialogHeader>
          <DialogTitle>Galeria de modelos</DialogTitle>
          <DialogDescription>
            Modelos prontos para começar. "Usar modelo" cria uma cópia em rascunho para você
            ajustar. Nada é publicado nem enviado até você publicar.
          </DialogDescription>
        </DialogHeader>
        {carregando ? (
          <p className="text-sm text-muted-foreground">Carregando os modelos...</p>
        ) : null}
        {erro ? (
          <p role="alert" className="text-sm text-destructive">
            Não deu para carregar os modelos agora. Tente de novo.
          </p>
        ) : null}
        {!carregando && !erro && modelos.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhum modelo disponível.</p>
        ) : null}
        <div className="grid gap-3 md:grid-cols-2">
          {modelos.map((m) => (
            <article
              key={m.key}
              data-testid="fluxo-modelo"
              className="eva-panel-soft flex flex-col gap-2 rounded-2xl p-4 text-sm"
            >
              <header className="flex items-start justify-between gap-2">
                <h3 className="font-semibold text-foreground">{m.nome}</h3>
                {m.categoria ? <StatusBadge tone="neutral">{m.categoria}</StatusBadge> : null}
              </header>
              {m.objetivo ? (
                <p className="text-xs text-muted-foreground">
                  <span className="font-semibold text-foreground">Objetivo: </span>
                  {m.objetivo}
                </p>
              ) : null}
              {m.gatilho ? (
                <p className="text-xs text-muted-foreground">
                  <span className="font-semibold text-foreground">Gatilho: </span>
                  {m.gatilho}
                </p>
              ) : null}
              <ul className="space-y-1.5">
                {m.mensagens.map((msg) => (
                  <li key={msg.id} className="rounded-lg bg-muted/40 p-2 text-xs leading-5">
                    <span className="block font-semibold text-foreground">{msg.label}</span>
                    {msg.texto}
                  </li>
                ))}
              </ul>
              {m.travas.length ? (
                <p className="text-[0.7rem] text-muted-foreground">
                  Travas: {m.travas.join("; ")}.
                </p>
              ) : null}
              <Button
                size="sm"
                className="mt-auto self-start"
                data-testid="fluxo-modelo-usar"
                disabled={usando !== null}
                onClick={() => onUsar(m)}
              >
                {usando === m.key ? <Loader2 className="size-4 animate-spin" /> : null} Usar modelo
              </Button>
            </article>
          ))}
        </div>
      </DialogContent>
    </Dialog>
  );
}
