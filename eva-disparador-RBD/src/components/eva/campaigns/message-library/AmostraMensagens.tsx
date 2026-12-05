import { useMemo, useState } from "react";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { WhatsAppBubble } from "@/components/eva/campaigns/WhatsAppBubble";
import { EmptyDataState } from "@/components/eva/ds";
import { ETAPAS, gerarAmostra, type Arvore, type Etapa } from "@/lib/eva/campaigns/message-library";
import { CLASSE_DIALOG } from "./uso-biblioteca";

/** 20 mensagens montadas com as versões ativas do segmento e contatos fictícios. Não envia nada. */
export function AmostraMensagens({
  arvore,
  slug,
  onFechar,
}: {
  arvore: Arvore;
  slug: string;
  onFechar: () => void;
}) {
  const [etapa, setEtapa] = useState<Etapa>("abertura");
  const [followupAposHoras, setFollowupAposHoras] = useState<24 | 72>(24);
  const segmento = arvore.segmentos.find((item) => item.slug === slug) ?? null;
  const itens = useMemo(
    () =>
      segmento
        ? gerarAmostra(segmento, arvore.pecas, new Date(), etapa, 20, followupAposHoras)
        : [],
    [segmento, arvore.pecas, etapa, followupAposHoras],
  );
  const montadas = itens.filter((item) => item.ok);
  const primeiraFalha = itens.find((item) => !item.ok);

  return (
    <Dialog open onOpenChange={(aberto) => (!aberto ? onFechar() : undefined)}>
      <DialogContent className={CLASSE_DIALOG}>
        <DialogHeader>
          <DialogTitle>20 mensagens de exemplo</DialogTitle>
          <DialogDescription>
            {segmento?.nome ?? "Segmento"}: montadas com as versões ativas e cinco contatos
            fictícios. Nada é enviado.
          </DialogDescription>
        </DialogHeader>
        <div className="flex flex-wrap gap-2" role="group" aria-label="Etapa da conversa">
          {ETAPAS.map((item) => (
            <Button
              key={item.chave}
              variant={etapa === item.chave ? "default" : "outline"}
              size="sm"
              className="min-h-11 sm:min-h-9"
              aria-pressed={etapa === item.chave}
              onClick={() => setEtapa(item.chave)}
            >
              {item.rotulo}
            </Button>
          ))}
        </div>
        {etapa === "followup" ? (
          <div className="max-w-sm space-y-2">
            <label htmlFor="mv-amostra-followup" className="text-sm font-medium">
              Intervalo do follow-up
            </label>
            <Select
              value={String(followupAposHoras)}
              onValueChange={(valor) => setFollowupAposHoras(valor === "72" ? 72 : 24)}
            >
              <SelectTrigger id="mv-amostra-followup" className="min-h-11 sm:min-h-9">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="24">24 horas</SelectItem>
                <SelectItem value="72">72 horas</SelectItem>
              </SelectContent>
            </Select>
          </div>
        ) : null}
        {montadas.length === 0 ? (
          <EmptyDataState
            title="Ainda não dá para montar"
            description={
              primeiraFalha && !primeiraFalha.ok
                ? primeiraFalha.motivo
                : "Não há versões ativas para esta etapa."
            }
          />
        ) : (
          <ul className="space-y-3" aria-label="Mensagens de exemplo">
            {itens.map((item) => (
              <li key={item.indice} className="space-y-1">
                {item.ok ? (
                  item.bolhas.map((bolha, posicao) => (
                    <WhatsAppBubble
                      key={posicao}
                      text={bolha}
                      label={posicao === 0 ? `${item.indice + 1}. ${item.rotulo}` : undefined}
                    />
                  ))
                ) : (
                  <p className="rounded-lg bg-muted/60 p-3 text-xs text-muted-foreground">
                    {item.indice + 1}. {item.rotulo}: {item.motivo}
                  </p>
                )}
              </li>
            ))}
          </ul>
        )}
      </DialogContent>
    </Dialog>
  );
}
