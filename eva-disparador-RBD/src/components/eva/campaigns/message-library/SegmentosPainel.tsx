import { useMemo, useState } from "react";
import { Archive, ArrowDown, ArrowUp, Eye, GripVertical, Pencil, Plus, Trash2 } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ConfirmAction, EmptyDataState } from "@/components/eva/ds";
import {
  arquivarSegmento,
  ordenarSegmentos,
  salvarSegmento,
} from "@/lib/eva/campaigns/message-library-client";
import {
  contarPecas,
  lerCnaes,
  moverItem,
  resumoHorarios,
  rotuloAudiencia,
  slugDoSegmento,
  validarSegmento,
  type Arvore,
  type Audiencia,
  type FaixaHorario,
  type SegmentoRow,
} from "@/lib/eva/campaigns/message-library";
import { CLASSE_DIALOG, useAcao } from "./uso-biblioteca";

const BOTAO = "min-h-11 sm:min-h-9";

function FormularioSegmento({
  empresaId,
  segmento,
  existentes,
  proximaOrdem,
  onFechar,
}: {
  empresaId: string;
  segmento: SegmentoRow | null;
  existentes: string[];
  proximaOrdem: number;
  onFechar: () => void;
}) {
  const { ocupado, executar } = useAcao(empresaId);
  const [nome, setNome] = useState(segmento?.nome ?? "");
  const [audiencia, setAudiencia] = useState<Audiencia>(segmento?.audiencia ?? "mei");
  const [cnaesTexto, setCnaesTexto] = useState((segmento?.cnaes ?? []).join(", "));
  const [horarios, setHorarios] = useState<FaixaHorario[]>(segmento?.horarios ?? []);
  const [erros, setErros] = useState<string[]>([]);

  const mudarFaixa = (indice: number, campo: keyof FaixaHorario, valor: string) =>
    setHorarios((atual) =>
      atual.map((faixa, i) => (i === indice ? { ...faixa, [campo]: valor } : faixa)),
    );

  const salvar = async () => {
    const problemas = validarSegmento({ nome, cnaesTexto, horarios });
    setErros(problemas);
    if (problemas.length > 0) return;
    const deu = await executar(
      () =>
        salvarSegmento(empresaId, {
          slug: segmento?.slug ?? slugDoSegmento(nome, audiencia, existentes),
          nome: nome.trim(),
          audiencia,
          cnaes: lerCnaes(cnaesTexto).cnaes,
          ordem: segmento?.ordem ?? proximaOrdem,
          horarios,
          horarioChuva: segmento?.horarioChuva ?? null,
          ativo: segmento?.ativo ?? true,
        }),
      segmento ? "Segmento atualizado." : "Segmento criado.",
    );
    if (deu) onFechar();
  };

  return (
    <Dialog open onOpenChange={(aberto) => (!aberto ? onFechar() : undefined)}>
      <DialogContent className={CLASSE_DIALOG}>
        <DialogHeader>
          <DialogTitle>{segmento ? "Editar segmento" : "Novo segmento"}</DialogTitle>
          <DialogDescription>
            O segmento junta negócios parecidos para receber mensagens do mesmo jeito.
          </DialogDescription>
        </DialogHeader>
        <div className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="mv-seg-nome">Nome do segmento</Label>
            <Input
              id="mv-seg-nome"
              value={nome}
              maxLength={80}
              onChange={(evento) => setNome(evento.target.value)}
            />
          </div>
          <div className="space-y-2">
            <Label htmlFor="mv-seg-audiencia">Para quem</Label>
            <Select
              value={audiencia}
              onValueChange={(valor) => setAudiencia(valor === "b2b" ? "b2b" : "mei")}
              disabled={segmento !== null}
            >
              <SelectTrigger id="mv-seg-audiencia" className="min-h-11 sm:min-h-9">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="mei">MEI (microempreendedor)</SelectItem>
                <SelectItem value="b2b">Empresas</SelectItem>
              </SelectContent>
            </Select>
          </div>
          <div className="space-y-2">
            <Label htmlFor="mv-seg-cnaes">CNAEs do segmento, separados por vírgula</Label>
            <Input
              id="mv-seg-cnaes"
              value={cnaesTexto}
              placeholder="Ex.: 9602501, 9602502"
              onChange={(evento) => setCnaesTexto(evento.target.value)}
            />
            <p className="text-xs text-muted-foreground">
              Dá para usar só o começo do código (por exemplo, 9602 pega todos que começam com ele).
            </p>
          </div>
          <fieldset className="space-y-2">
            <legend className="text-sm font-medium">Melhores horários de envio</legend>
            <p className="text-xs text-muted-foreground">
              Sempre entre 08:00 e 20:00. Sem horário marcado, vale a janela inteira.
            </p>
            {horarios.map((faixa, indice) => (
              <div key={indice} className="flex flex-wrap items-end gap-2">
                <div className="space-y-1">
                  <Label htmlFor={`mv-inicio-${indice}`}>Começa às</Label>
                  <Input
                    id={`mv-inicio-${indice}`}
                    type="time"
                    min="08:00"
                    max="20:00"
                    value={faixa.inicio}
                    onChange={(evento) => mudarFaixa(indice, "inicio", evento.target.value)}
                  />
                </div>
                <div className="space-y-1">
                  <Label htmlFor={`mv-fim-${indice}`}>Termina às</Label>
                  <Input
                    id={`mv-fim-${indice}`}
                    type="time"
                    min="08:00"
                    max="20:00"
                    value={faixa.fim}
                    onChange={(evento) => mudarFaixa(indice, "fim", evento.target.value)}
                  />
                </div>
                <Button
                  type="button"
                  variant="ghost"
                  size="icon"
                  className="min-h-11 min-w-11 sm:min-h-9 sm:min-w-9"
                  aria-label={`Remover horário ${indice + 1}`}
                  onClick={() => setHorarios((atual) => atual.filter((_, i) => i !== indice))}
                >
                  <Trash2 className="h-4 w-4" aria-hidden />
                </Button>
              </div>
            ))}
            <Button
              type="button"
              variant="outline"
              size="sm"
              className={BOTAO}
              onClick={() => setHorarios((atual) => [...atual, { inicio: "09:00", fim: "11:00" }])}
            >
              <Plus className="mr-1.5 h-4 w-4" aria-hidden /> Adicionar horário
            </Button>
          </fieldset>
          {erros.length > 0 ? (
            <ul
              className="eva-tone-danger list-disc space-y-1 rounded-lg border p-3 pl-8 text-sm"
              role="alert"
            >
              {erros.map((erro) => (
                <li key={erro}>{erro}</li>
              ))}
            </ul>
          ) : null}
        </div>
        <DialogFooter className="gap-2">
          <Button variant="outline" className={BOTAO} onClick={onFechar}>
            Cancelar
          </Button>
          <Button className={BOTAO} disabled={ocupado} onClick={() => void salvar()}>
            {ocupado ? "Salvando…" : "Salvar segmento"}
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

/** Lista de segmentos: ordem por arrastar (ou botões), criar, editar e arquivar. */
export function SegmentosPainel({
  arvore,
  empresaId,
  onVerAmostra,
}: {
  arvore: Arvore;
  empresaId: string;
  onVerAmostra: (slug: string) => void;
}) {
  const { ocupado, executar } = useAcao(empresaId);
  const { podeEditar, pecas } = arvore;
  const [ordemLocal, setOrdemLocal] = useState<string[] | null>(null);
  const [arrastando, setArrastando] = useState<number | null>(null);
  const [formulario, setFormulario] = useState<{ segmento: SegmentoRow | null } | null>(null);

  const lista = useMemo(() => {
    if (!ordemLocal) return arvore.segmentos;
    const porSlug = new Map(arvore.segmentos.map((item) => [item.slug, item]));
    const ordenados = ordemLocal
      .map((slug) => porSlug.get(slug))
      .filter((item): item is SegmentoRow => item !== undefined);
    const restantes = arvore.segmentos.filter((item) => !ordemLocal.includes(item.slug));
    return [...ordenados, ...restantes];
  }, [arvore.segmentos, ordemLocal]);

  const mover = async (de: number, para: number) => {
    if (de === para || para < 0 || para >= lista.length) return;
    const novos = moverItem(
      lista.map((item) => item.slug),
      de,
      para,
    );
    setOrdemLocal(novos);
    await executar(() => ordenarSegmentos(empresaId, novos), "Ordem de prioridade salva.");
    setOrdemLocal(null);
  };

  const proximaOrdem = Math.max(0, ...arvore.segmentos.map((item) => item.ordem)) + 10;

  return (
    <div className="space-y-4">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
        <p className="max-w-2xl text-sm text-muted-foreground">
          {podeEditar ? "Arraste um segmento (ou use as setas) para mudar a ordem. " : ""}
          Quanto mais no alto o segmento, mais prioridade ele ganha na fila de envios.
        </p>
        {podeEditar ? (
          <Button className={BOTAO} onClick={() => setFormulario({ segmento: null })}>
            <Plus className="mr-1.5 h-4 w-4" aria-hidden /> Novo segmento
          </Button>
        ) : null}
      </div>

      {lista.length === 0 ? (
        <EmptyDataState
          title="Nenhum segmento ainda"
          description="Crie o primeiro segmento para organizar as mensagens por tipo de negócio."
          action={
            podeEditar ? (
              <Button className="min-h-11" onClick={() => setFormulario({ segmento: null })}>
                <Plus className="mr-1.5 h-4 w-4" aria-hidden /> Criar segmento
              </Button>
            ) : undefined
          }
        />
      ) : (
        <ol className="space-y-3" aria-label="Segmentos por prioridade">
          {lista.map((item, indice) => {
            const contagem = contarPecas(pecas, { segmento: item.slug });
            const geral = item.slug.endsWith("_generico");
            return (
              <li
                key={item.slug}
                draggable={podeEditar && !ocupado}
                onDragStart={() => setArrastando(indice)}
                onDragOver={(evento) => {
                  if (podeEditar && arrastando !== null) evento.preventDefault();
                }}
                onDrop={(evento) => {
                  evento.preventDefault();
                  if (arrastando !== null) void mover(arrastando, indice);
                  setArrastando(null);
                }}
                onDragEnd={() => setArrastando(null)}
              >
                <GlassCard
                  as="article"
                  className={`space-y-3 p-4 ${arrastando === indice ? "opacity-60" : ""}`}
                >
                  <div className="flex items-start gap-3">
                    {podeEditar ? (
                      <GripVertical
                        className="mt-1 h-5 w-5 shrink-0 cursor-grab text-muted-foreground"
                        aria-hidden
                      />
                    ) : null}
                    <div className="min-w-0 flex-1 space-y-1">
                      <div className="flex flex-wrap items-center gap-2">
                        <span className="text-sm font-semibold text-muted-foreground">
                          {indice + 1}º
                        </span>
                        <h3 className="break-words font-semibold">{item.nome}</h3>
                        <StatusBadge tone="info">{rotuloAudiencia(item.audiencia)}</StatusBadge>
                        {!item.ativo ? <StatusBadge tone="neutral">Pausado</StatusBadge> : null}
                      </div>
                      <p className="text-sm text-muted-foreground">
                        {item.cnaes.length === 0
                          ? "Segmento geral: serve de reserva para quem não cai em nenhum outro."
                          : `${item.cnaes.length} CNAE${item.cnaes.length === 1 ? "" : "s"}`}{" "}
                        · {contagem.total} versões · {resumoHorarios(item.horarios)}
                      </p>
                    </div>
                  </div>
                  <div className="flex flex-wrap gap-2">
                    {podeEditar ? (
                      <>
                        <Button
                          variant="outline"
                          size="icon"
                          className="min-h-11 min-w-11 sm:min-h-9 sm:min-w-9"
                          aria-label={`Subir ${item.nome}`}
                          disabled={indice === 0 || ocupado}
                          onClick={() => void mover(indice, indice - 1)}
                        >
                          <ArrowUp className="h-4 w-4" aria-hidden />
                        </Button>
                        <Button
                          variant="outline"
                          size="icon"
                          className="min-h-11 min-w-11 sm:min-h-9 sm:min-w-9"
                          aria-label={`Descer ${item.nome}`}
                          disabled={indice === lista.length - 1 || ocupado}
                          onClick={() => void mover(indice, indice + 1)}
                        >
                          <ArrowDown className="h-4 w-4" aria-hidden />
                        </Button>
                      </>
                    ) : null}
                    <Button
                      variant="outline"
                      size="sm"
                      className={BOTAO}
                      onClick={() => onVerAmostra(item.slug)}
                    >
                      <Eye className="mr-1.5 h-4 w-4" aria-hidden /> Ver 20 mensagens de exemplo
                    </Button>
                    {podeEditar ? (
                      <Button
                        variant="outline"
                        size="sm"
                        className={BOTAO}
                        onClick={() => setFormulario({ segmento: item })}
                      >
                        <Pencil className="mr-1.5 h-4 w-4" aria-hidden /> Editar
                      </Button>
                    ) : null}
                    {podeEditar && !geral ? (
                      <ConfirmAction
                        trigger={
                          <Button variant="ghost" size="sm" className={BOTAO} disabled={ocupado}>
                            <Archive className="mr-1.5 h-4 w-4" aria-hidden /> Arquivar
                          </Button>
                        }
                        title="Arquivar este segmento?"
                        description="Ele sai da lista e deixa de receber prioridade, mas as versões de mensagem dele ficam guardadas."
                        confirmLabel="Arquivar segmento"
                        onConfirm={() =>
                          void executar(
                            () => arquivarSegmento(empresaId, item.slug),
                            "Segmento arquivado.",
                          )
                        }
                      />
                    ) : null}
                  </div>
                </GlassCard>
              </li>
            );
          })}
        </ol>
      )}

      {formulario ? (
        <FormularioSegmento
          key={formulario.segmento?.slug ?? "novo"}
          empresaId={empresaId}
          segmento={formulario.segmento}
          existentes={arvore.segmentos.map((item) => item.slug)}
          proximaOrdem={proximaOrdem}
          onFechar={() => setFormulario(null)}
        />
      ) : null}
    </div>
  );
}
