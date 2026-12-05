import { useQuery } from "@tanstack/react-query";
import { Undo2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { GlassCard } from "@/components/eva";
import { ConfirmAction, EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { carregarHistorico, voltarParaVersao } from "@/lib/eva/campaigns/message-library-client";
import {
  formatarDataHora,
  rotuloAutor,
  rotuloStatus,
  rotuloTipoHistorico,
  type PecaRow,
} from "@/lib/eva/campaigns/message-library";
import { CLASSE_DIALOG, useAcao } from "./uso-biblioteca";

/** Histórico de uma versão: quem mudou, quando, texto antes e depois, e como voltar atrás. */
export function HistoricoPeca({
  empresaId,
  userId,
  peca,
  podeEditar,
  onFechar,
}: {
  empresaId: string;
  userId: string | null;
  peca: PecaRow;
  podeEditar: boolean;
  onFechar: () => void;
}) {
  const { ocupado, executar } = useAcao(empresaId);
  const historico = useQuery({
    queryKey: ["eva", "message-library", "historico", peca.id, peca.versao],
    queryFn: () => carregarHistorico(peca.id),
  });

  return (
    <Dialog open onOpenChange={(aberto) => (!aberto ? onFechar() : undefined)}>
      <DialogContent className={CLASSE_DIALOG}>
        <DialogHeader>
          <DialogTitle>Histórico da versão</DialogTitle>
          <DialogDescription>
            Tudo o que mudou nesta versão fica guardado. Nada é apagado.
          </DialogDescription>
        </DialogHeader>
        {historico.isLoading ? (
          <LoadingState rows={2} label="Carregando histórico" />
        ) : historico.error ? (
          <ErrorDataState compact onRetry={() => void historico.refetch()} />
        ) : (historico.data ?? []).length === 0 ? (
          <EmptyDataState description="Esta versão ainda não tem mudanças registradas." />
        ) : (
          <ol className="space-y-3">
            {(historico.data ?? []).map((item) => {
              const podeVoltar =
                podeEditar &&
                item.tipo !== "status" &&
                item.textoDepois !== null &&
                item.textoDepois !== peca.texto;
              return (
                <li key={item.id}>
                  <GlassCard as="article" className="space-y-2 p-4 text-sm">
                    <div className="flex flex-wrap items-baseline justify-between gap-2">
                      <p className="font-semibold">
                        {rotuloTipoHistorico(item.tipo)} · versão {item.versao}
                      </p>
                      <p className="text-xs text-muted-foreground">
                        {rotuloAutor(item.por, userId)} · {formatarDataHora(item.em)}
                      </p>
                    </div>
                    {item.tipo === "status" ? (
                      <p>
                        {rotuloStatus(item.statusAntes)} → {rotuloStatus(item.statusDepois)}
                        {item.motivo ? ` (${item.motivo})` : ""}
                      </p>
                    ) : (
                      <div className="grid gap-2 sm:grid-cols-2">
                        <div>
                          <p className="text-xs text-muted-foreground">Antes</p>
                          <p className="whitespace-pre-wrap break-words">
                            {item.textoAntes ?? "—"}
                          </p>
                        </div>
                        <div>
                          <p className="text-xs text-muted-foreground">Depois</p>
                          <p className="whitespace-pre-wrap break-words">
                            {item.textoDepois ?? "—"}
                          </p>
                        </div>
                      </div>
                    )}
                    {podeVoltar ? (
                      <ConfirmAction
                        trigger={
                          <Button
                            variant="outline"
                            size="sm"
                            className="min-h-11 sm:min-h-9"
                            disabled={ocupado}
                          >
                            <Undo2 className="mr-1.5 h-4 w-4" aria-hidden /> Voltar para esta versão
                          </Button>
                        }
                        title="Voltar para esta versão?"
                        description="O texto atual será trocado por este. O texto de agora continua guardado no histórico."
                        confirmLabel="Voltar para esta versão"
                        onConfirm={() =>
                          void executar(
                            () => voltarParaVersao(peca.id, item.id),
                            "Texto restaurado.",
                          ).then((deu) => {
                            if (deu) onFechar();
                          })
                        }
                      />
                    ) : null}
                  </GlassCard>
                </li>
              );
            })}
          </ol>
        )}
      </DialogContent>
    </Dialog>
  );
}
