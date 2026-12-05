import { Archive, Check, Copy, History, Pause, Pencil, Play, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard } from "@/components/eva";
import { ConfirmAction } from "@/components/eva/ds";
import {
  duplicarPeca,
  mudarSituacaoPeca,
  type AcaoPeca,
} from "@/lib/eva/campaigns/message-library-client";
import {
  formatarNumero,
  formatarPct,
  taxaPct,
  type PecaRow,
} from "@/lib/eva/campaigns/message-library";
import { SelosPeca } from "./compartilhado";
import { useAcao } from "./uso-biblioteca";

const BOTAO = "min-h-11 sm:min-h-9";

/** Uma versão de peça: texto, selos, resumo de resultado e as ações permitidas. */
export function PecaCard({
  peca,
  empresaId,
  vencedora,
  podeEditar,
  onEditar,
  onHistorico,
}: {
  peca: PecaRow;
  empresaId: string;
  vencedora: boolean;
  podeEditar: boolean;
  onEditar: () => void;
  onHistorico: () => void;
}) {
  const { ocupado, executar } = useAcao(empresaId);

  const mudar = (acao: AcaoPeca, sucesso: string) =>
    void executar(() => mudarSituacaoPeca(peca.id, acao), sucesso);

  return (
    <GlassCard as="article" className="space-y-3 p-4">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <SelosPeca peca={peca} vencedora={vencedora} />
        <span className="text-xs text-muted-foreground">Versão {peca.versao}</span>
      </div>
      <p className="whitespace-pre-wrap break-words text-base leading-relaxed">{peca.texto}</p>
      {peca.etapa === "followup" && peca.followupAposHoras ? (
        <p className="text-xs text-muted-foreground">
          Follow-up após {peca.followupAposHoras} horas
        </p>
      ) : null}
      {peca.motivoPausa && (peca.status === "pausada_auto" || peca.status === "pausada") ? (
        <p className="text-sm text-muted-foreground">Motivo: {peca.motivoPausa}</p>
      ) : null}
      <p className="text-sm text-muted-foreground">
        {formatarNumero(peca.enviados)} envios · {formatarNumero(peca.respostas)} respostas (
        {formatarPct(taxaPct(peca.respostas, peca.enviados))})
      </p>
      <div className="flex flex-wrap gap-2">
        <Button variant="outline" size="sm" className={BOTAO} onClick={onHistorico}>
          <History className="mr-1.5 h-4 w-4" aria-hidden /> Histórico
        </Button>
        {podeEditar ? (
          <>
            <Button variant="outline" size="sm" className={BOTAO} onClick={onEditar}>
              <Pencil className="mr-1.5 h-4 w-4" aria-hidden /> Editar texto
            </Button>
            <Button
              variant="outline"
              size="sm"
              className={BOTAO}
              disabled={ocupado}
              onClick={() =>
                void executar(
                  () => duplicarPeca(peca.id),
                  "Cópia criada. Ela fica aguardando aprovação.",
                )
              }
            >
              <Copy className="mr-1.5 h-4 w-4" aria-hidden /> Duplicar
            </Button>
            {peca.status === "aguardando_aprovacao" || peca.status === "reprovada" ? (
              <Button
                size="sm"
                className={BOTAO}
                disabled={ocupado}
                onClick={() => mudar("aprovar", "Versão aprovada. Ela já pode ser usada.")}
              >
                <Check className="mr-1.5 h-4 w-4" aria-hidden /> Aprovar
              </Button>
            ) : null}
            {peca.status === "aguardando_aprovacao" ? (
              <ConfirmAction
                trigger={
                  <Button variant="outline" size="sm" className={BOTAO} disabled={ocupado}>
                    <X className="mr-1.5 h-4 w-4" aria-hidden /> Reprovar
                  </Button>
                }
                title="Reprovar esta versão?"
                description="Ela não será usada nos envios. Você ainda pode aprová-la depois."
                confirmLabel="Reprovar versão"
                destructive
                onConfirm={() => mudar("reprovar", "Versão reprovada.")}
              />
            ) : null}
            {peca.status === "aprovada" ? (
              <Button
                variant="outline"
                size="sm"
                className={BOTAO}
                disabled={ocupado}
                onClick={() => mudar("pausar", "Versão pausada. Ela não será usada.")}
              >
                <Pause className="mr-1.5 h-4 w-4" aria-hidden /> Pausar
              </Button>
            ) : null}
            {peca.status === "pausada" || peca.status === "pausada_auto" ? (
              <Button
                variant="outline"
                size="sm"
                className={BOTAO}
                disabled={ocupado}
                onClick={() => mudar("reativar", "Versão reativada. Ela volta a ser usada.")}
              >
                <Play className="mr-1.5 h-4 w-4" aria-hidden /> Reativar
              </Button>
            ) : null}
            <ConfirmAction
              trigger={
                <Button variant="ghost" size="sm" className={BOTAO} disabled={ocupado}>
                  <Archive className="mr-1.5 h-4 w-4" aria-hidden /> Arquivar
                </Button>
              }
              title="Arquivar esta versão?"
              description="Ela deixa de ser usada e some da lista, mas fica guardada: nada é apagado."
              confirmLabel="Arquivar versão"
              onConfirm={() => mudar("arquivar", "Versão arquivada.")}
            />
          </>
        ) : null}
      </div>
    </GlassCard>
  );
}
