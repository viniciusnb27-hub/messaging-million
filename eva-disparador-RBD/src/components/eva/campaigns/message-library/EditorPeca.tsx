import { useMemo, useRef, useState } from "react";
import { AlertTriangle } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { WhatsAppBubble } from "@/components/eva/campaigns/WhatsAppBubble";
import { salvarPeca } from "@/lib/eva/campaigns/message-library-client";
import {
  VARIAVEIS,
  extrasDosFatos,
  fatosDaPeca,
  inserirVariavel,
  leadsFicticios,
  renderizarPeca,
  rotuloEtapa,
  rotuloParte,
  validarPeca,
  type Audiencia,
  type Etapa,
  type OutraVersao,
  type Parte,
  type PecaRow,
} from "@/lib/eva/campaigns/message-library";
import { CLASSE_DIALOG, useAcao } from "./uso-biblioteca";

export type AlvoEditor = {
  segmento: string;
  segmentoNome: string;
  audiencia: Audiencia;
  etapa: Etapa;
  parte: Parte;
};

/** Editor de uma versão: variáveis por botão, prévia com 5 contatos fictícios e conferência ao salvar. */
export function EditorPeca({
  empresaId,
  alvo,
  peca,
  outras,
  onFechar,
}: {
  empresaId: string;
  alvo: AlvoEditor;
  peca: PecaRow | null;
  outras: OutraVersao[];
  onFechar: () => void;
}) {
  const { ocupado, executar } = useAcao(empresaId);
  const [textoAtual, setTextoAtual] = useState(peca?.texto ?? "");
  const [extras, setExtras] = useState(extrasDosFatos(peca?.fatos ?? []));
  const [followupAposHoras, setFollowupAposHoras] = useState<24 | 72>(
    peca?.followupAposHoras ?? 24,
  );
  const campo = useRef<HTMLTextAreaElement | null>(null);
  const agora = useMemo(() => new Date(), []);
  const leads = useMemo(() => leadsFicticios(agora), [agora]);

  const validacao = useMemo(
    () =>
      validarPeca({
        texto: textoAtual,
        etapa: alvo.etapa,
        parte: alvo.parte,
        outras,
        idAtual: peca?.id ?? null,
        extras,
      }),
    [textoAtual, alvo.etapa, alvo.parte, outras, peca?.id, extras],
  );
  const previas = useMemo(
    () =>
      leads.map((lead) => renderizarPeca(textoAtual, validacao.fatos, lead, agora, alvo.audiencia)),
    [leads, textoAtual, validacao.fatos, agora, alvo.audiencia],
  );

  const inserir = (chave: string) => {
    const elemento = campo.current;
    const inicio = elemento?.selectionStart ?? textoAtual.length;
    const fim = elemento?.selectionEnd ?? textoAtual.length;
    const resultado = inserirVariavel(textoAtual, inicio, fim, chave);
    setTextoAtual(resultado.texto);
    requestAnimationFrame(() => {
      campo.current?.focus();
      campo.current?.setSelectionRange(resultado.cursor, resultado.cursor);
    });
  };

  const salvar = async () => {
    if (!validacao.ok) return;
    const deu = await executar(
      () =>
        salvarPeca(empresaId, peca?.id ?? null, {
          segmento: alvo.segmento,
          etapa: alvo.etapa,
          parte: alvo.parte,
          texto: textoAtual.trim(),
          fatos: fatosDaPeca(textoAtual.trim(), extras),
          followupAposHoras: alvo.etapa === "followup" ? followupAposHoras : null,
        }),
      peca ? "Texto salvo. Ele vale a partir dos próximos envios." : "Versão criada e ativa.",
    );
    if (deu) onFechar();
  };

  const excesso = validacao.tamanho > validacao.limite;

  return (
    <Dialog open onOpenChange={(aberto) => (!aberto ? onFechar() : undefined)}>
      <DialogContent className={CLASSE_DIALOG}>
        <DialogHeader>
          <DialogTitle>{peca ? "Editar texto da versão" : "Nova versão"}</DialogTitle>
          <DialogDescription>
            {alvo.segmentoNome} · {rotuloEtapa(alvo.etapa)} · {rotuloParte(alvo.parte)}
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-4">
          {alvo.etapa === "followup" ? (
            <div className="space-y-2">
              <Label htmlFor="mv-followup-horas">Quando enviar</Label>
              <Select
                value={String(followupAposHoras)}
                onValueChange={(valor) => setFollowupAposHoras(valor === "72" ? 72 : 24)}
              >
                <SelectTrigger id="mv-followup-horas" className="min-h-11 sm:min-h-9">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="24">24 horas após a resposta</SelectItem>
                  <SelectItem value="72">72 horas após a resposta</SelectItem>
                </SelectContent>
              </Select>
            </div>
          ) : null}
          <div className="space-y-2">
            <Label htmlFor="mv-texto">Texto da versão</Label>
            <Textarea
              id="mv-texto"
              ref={campo}
              value={textoAtual}
              onChange={(evento) => setTextoAtual(evento.target.value)}
              rows={4}
              maxLength={400}
              aria-describedby="mv-texto-ajuda"
            />
            <p
              id="mv-texto-ajuda"
              className={`text-xs ${excesso ? "text-destructive" : "text-muted-foreground"}`}
            >
              Cerca de {validacao.tamanho} de {validacao.limite} caracteres, com as variáveis
              preenchidas. Para sortear uma opção, escreva entre colchetes: [Oi|Olá].
            </p>
          </div>

          <div className="space-y-2">
            <p className="text-sm font-medium">Inserir no texto</p>
            <div className="flex flex-wrap gap-2">
              {VARIAVEIS.map((variavel) => (
                <Button
                  key={variavel.chave}
                  type="button"
                  variant="outline"
                  size="sm"
                  className="h-auto min-h-11 flex-col items-start gap-0 px-3 py-1.5 text-left sm:min-h-9"
                  onClick={() => inserir(variavel.chave)}
                  title={`Exemplo: ${variavel.exemplo}`}
                >
                  <span>{variavel.rotulo}</span>
                  <span className="text-[11px] font-normal text-muted-foreground">
                    ex.: {variavel.exemplo}
                  </span>
                </Button>
              ))}
            </div>
          </div>

          <fieldset className="space-y-2">
            <legend className="text-sm font-medium">Quando usar esta versão</legend>
            <div className="flex items-center gap-3">
              <Checkbox
                id="mv-aniversario"
                checked={extras.aniversario}
                onCheckedChange={(marcado) =>
                  setExtras({ aniversario: marcado === true, novo: false })
                }
              />
              <Label htmlFor="mv-aniversario" className="min-h-11 flex-1 content-center">
                Só no mês de aniversário do CNPJ
              </Label>
            </div>
            <div className="flex items-center gap-3">
              <Checkbox
                id="mv-novo"
                checked={extras.novo}
                onCheckedChange={(marcado) =>
                  setExtras({ novo: marcado === true, aniversario: false })
                }
              />
              <Label htmlFor="mv-novo" className="min-h-11 flex-1 content-center">
                Só empresa aberta este ano
              </Label>
            </div>
          </fieldset>

          {validacao.erros.length > 0 || validacao.parecida ? (
            <div className="eva-tone-danger space-y-1 rounded-lg border p-3 text-sm" role="alert">
              <p className="flex items-center gap-2 font-medium">
                <AlertTriangle className="h-4 w-4" aria-hidden /> Ajuste antes de salvar
              </p>
              <ul className="list-disc space-y-1 pl-5">
                {validacao.erros.map((erro) => (
                  <li key={erro}>{erro}</li>
                ))}
                {validacao.parecida ? (
                  <li>
                    Parecida demais com outra versão deste mesmo grupo: &ldquo;
                    {validacao.parecida.texto}&rdquo;. Mude as palavras para a conversa não soar
                    repetida.
                  </li>
                ) : null}
              </ul>
            </div>
          ) : null}

          <section className="space-y-2" aria-label="Prévia com cinco contatos fictícios">
            <h3 className="text-sm font-medium">Prévia com 5 contatos fictícios</h3>
            <p className="text-xs text-muted-foreground">
              Nomes e negócios inventados. Na mensagem real, a Eva se apresenta e inclui o aviso
              para responder SAIR.
            </p>
            <ul className="space-y-3">
              {previas.map((previa) => (
                <li key={previa.leadId} className="space-y-1">
                  <WhatsAppBubble text={previa.texto || "…"} label={previa.rotulo} />
                  {!previa.usaria ? (
                    <p className="text-xs text-muted-foreground">
                      Esta versão não seria usada neste contato: falta {previa.faltando.join(", ")}.
                    </p>
                  ) : null}
                </li>
              ))}
            </ul>
          </section>
        </div>

        <DialogFooter className="gap-2">
          <Button variant="outline" className="min-h-11 sm:min-h-9" onClick={onFechar}>
            Cancelar
          </Button>
          <Button
            className="min-h-11 sm:min-h-9"
            disabled={ocupado || !validacao.ok}
            onClick={() => void salvar()}
          >
            {ocupado ? "Salvando…" : "Salvar versão"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}
