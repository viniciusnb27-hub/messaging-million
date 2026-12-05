import { useMemo, useState } from "react";
import { ArrowLeft, ChevronRight, Eye, Plus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard } from "@/components/eva";
import { EmptyDataState } from "@/components/eva/ds";
import { cn } from "@/lib/utils";
import {
  ETAPAS,
  contarPecas,
  partesDaEtapa,
  pecasVencedoras,
  rotuloAudiencia,
  rotuloEtapa,
  rotuloParte,
  PARTES,
  type Arvore,
  type Etapa,
  type Parte,
  type PecaRow,
  type SegmentoRow,
} from "@/lib/eva/campaigns/message-library";
import { ContagemPill } from "./compartilhado";
import { EditorPeca, type AlvoEditor } from "./EditorPeca";
import { HistoricoPeca } from "./HistoricoPeca";
import { PecaCard } from "./PecaCard";
import { ResultadosPecas } from "./ResultadosPecas";

type Caminho = { segmento: string | null; etapa: Etapa | null; parte: Parte | null };

const NOME_PRODUTO = "MobiMedical";

const ITEM =
  "flex min-h-11 w-full items-center justify-between gap-3 rounded-lg px-3 py-2 text-left text-sm transition-colors hover:bg-accent focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring";
const ITEM_ATIVO = "bg-accent font-semibold text-accent-foreground";

function Item({
  ativo,
  onClick,
  children,
  recuo = 0,
  expandido,
}: {
  ativo?: boolean;
  onClick: () => void;
  children: React.ReactNode;
  recuo?: 0 | 1 | 2;
  expandido?: boolean;
}) {
  return (
    <button
      type="button"
      onClick={onClick}
      aria-current={ativo ? "true" : undefined}
      aria-expanded={expandido}
      className={cn(ITEM, ativo && ITEM_ATIVO, recuo === 1 && "pl-6", recuo === 2 && "pl-10")}
    >
      {children}
    </button>
  );
}

/** Árvore Produto, Segmento, Etapa e Parte. No computador fica à esquerda; no celular vira camadas. */
export function ArvoreMensagens({
  arvore,
  empresaId,
  userId,
  onVerAmostra,
}: {
  arvore: Arvore;
  empresaId: string;
  userId: string | null;
  onVerAmostra: (slug: string) => void;
}) {
  const [caminho, setCaminho] = useState<Caminho>({ segmento: null, etapa: null, parte: null });
  const [editor, setEditor] = useState<{ alvo: AlvoEditor; peca: PecaRow | null } | null>(null);
  const [historico, setHistorico] = useState<PecaRow | null>(null);

  const { pecas, segmentos, podeEditar } = arvore;
  const vencedoras = useMemo(() => pecasVencedoras(pecas, arvore.config), [pecas, arvore.config]);
  const segmento = segmentos.find((item) => item.slug === caminho.segmento) ?? null;
  const total = contarPecas(pecas);

  const doNo = useMemo(
    () =>
      pecas.filter(
        (peca) =>
          peca.segmento === caminho.segmento &&
          peca.etapa === caminho.etapa &&
          peca.parte === caminho.parte,
      ),
    [pecas, caminho],
  );

  const escolherSegmento = (slug: string) =>
    setCaminho({ segmento: slug, etapa: null, parte: null });
  const escolherEtapa = (etapa: Etapa) => setCaminho((atual) => ({ ...atual, etapa, parte: null }));
  const escolherParte = (parte: Parte) => setCaminho((atual) => ({ ...atual, parte }));
  const voltar = () =>
    setCaminho((atual) =>
      atual.parte
        ? { ...atual, parte: null }
        : atual.etapa
          ? { ...atual, etapa: null }
          : { segmento: null, etapa: null, parte: null },
    );

  const abrirEditor = (peca: PecaRow | null) => {
    if (!segmento || !caminho.etapa || !caminho.parte) return;
    setEditor({
      alvo: {
        segmento: segmento.slug,
        segmentoNome: segmento.nome,
        audiencia: segmento.audiencia,
        etapa: caminho.etapa,
        parte: caminho.parte,
      },
      peca,
    });
  };

  // ── Árvore (computador) ──
  const arvoreLateral = (
    <nav aria-label="Árvore de mensagens" className="hidden space-y-1 lg:block">
      <p className="px-3 pb-1 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
        {NOME_PRODUTO} · {total.total} versões
      </p>
      {segmentos.map((item) => {
        const aberto = caminho.segmento === item.slug;
        const contagem = contarPecas(pecas, { segmento: item.slug });
        return (
          <div key={item.slug}>
            <Item
              ativo={aberto && !caminho.etapa}
              expandido={aberto}
              onClick={() => escolherSegmento(item.slug)}
            >
              <span className="min-w-0 break-words">{item.nome}</span>
              <ContagemPill total={contagem.total} aguardando={contagem.aguardando} />
            </Item>
            {aberto
              ? ETAPAS.map((etapa) => {
                  const etapaAberta = caminho.etapa === etapa.chave;
                  const c = contarPecas(pecas, { segmento: item.slug, etapa: etapa.chave });
                  return (
                    <div key={etapa.chave}>
                      <Item
                        recuo={1}
                        ativo={etapaAberta && !caminho.parte}
                        expandido={etapaAberta}
                        onClick={() => escolherEtapa(etapa.chave)}
                      >
                        <span>{etapa.rotulo}</span>
                        <ContagemPill total={c.total} aguardando={c.aguardando} />
                      </Item>
                      {etapaAberta
                        ? partesDaEtapa(etapa.chave, pecas).map((parte) => {
                            const cp = contarPecas(pecas, {
                              segmento: item.slug,
                              etapa: etapa.chave,
                              parte,
                            });
                            return (
                              <Item
                                key={parte}
                                recuo={2}
                                ativo={caminho.parte === parte}
                                onClick={() => escolherParte(parte)}
                              >
                                <span>{rotuloParte(parte)}</span>
                                <ContagemPill total={cp.total} aguardando={cp.aguardando} />
                              </Item>
                            );
                          })
                        : null}
                    </div>
                  );
                })
              : null}
          </div>
        );
      })}
    </nav>
  );

  // ── Camadas (celular) ──
  const camadas = (
    <nav aria-label="Árvore de mensagens" className="space-y-1 lg:hidden">
      {caminho.segmento ? (
        <Button variant="ghost" size="sm" className="mb-1 min-h-11" onClick={voltar}>
          <ArrowLeft className="mr-1.5 h-4 w-4" aria-hidden />
          {caminho.etapa ? (segmento?.nome ?? "Voltar") : "Todos os segmentos"}
        </Button>
      ) : null}
      {!caminho.segmento ? (
        <>
          <p className="px-3 pb-1 text-xs font-semibold uppercase tracking-wide text-muted-foreground">
            {NOME_PRODUTO} · escolha um segmento
          </p>
          {segmentos.map((item) => {
            const c = contarPecas(pecas, { segmento: item.slug });
            return (
              <Item key={item.slug} onClick={() => escolherSegmento(item.slug)}>
                <span className="min-w-0 break-words">{item.nome}</span>
                <span className="flex items-center gap-1">
                  <ContagemPill total={c.total} aguardando={c.aguardando} />
                  <ChevronRight className="h-4 w-4 text-muted-foreground" aria-hidden />
                </span>
              </Item>
            );
          })}
        </>
      ) : !caminho.etapa ? (
        <>
          <p className="px-3 pb-1 text-sm font-semibold">{segmento?.nome}</p>
          {ETAPAS.map((etapa) => {
            const c = contarPecas(pecas, { segmento: caminho.segmento ?? "", etapa: etapa.chave });
            return (
              <Item key={etapa.chave} onClick={() => escolherEtapa(etapa.chave)}>
                <span>{etapa.rotulo}</span>
                <span className="flex items-center gap-1">
                  <ContagemPill total={c.total} aguardando={c.aguardando} />
                  <ChevronRight className="h-4 w-4 text-muted-foreground" aria-hidden />
                </span>
              </Item>
            );
          })}
        </>
      ) : (
        <>
          <p className="px-3 pb-1 text-sm font-semibold">
            {segmento?.nome} · {rotuloEtapa(caminho.etapa)}
          </p>
          {partesDaEtapa(caminho.etapa, pecas).map((parte) => {
            const c = contarPecas(pecas, {
              segmento: caminho.segmento ?? "",
              etapa: caminho.etapa ?? undefined,
              parte,
            });
            return (
              <Item key={parte} onClick={() => escolherParte(parte)}>
                <span>{rotuloParte(parte)}</span>
                <span className="flex items-center gap-1">
                  <ContagemPill total={c.total} aguardando={c.aguardando} />
                  <ChevronRight className="h-4 w-4 text-muted-foreground" aria-hidden />
                </span>
              </Item>
            );
          })}
        </>
      )}
    </nav>
  );

  // ── Detalhe ──
  const detalhe = (() => {
    if (!segmento) {
      return (
        <EmptyDataState
          title="Escolha um segmento"
          description="Abra um segmento na árvore para ver as etapas, as partes e as versões de cada mensagem."
        />
      );
    }
    if (!caminho.etapa || !caminho.parte) {
      return (
        <ResumoSegmento
          segmento={segmento}
          onVerAmostra={() => onVerAmostra(segmento.slug)}
          semPecas={contarPecas(pecas, { segmento: segmento.slug }).total === 0}
        />
      );
    }
    const parteInfo = PARTES.find((item) => item.chave === caminho.parte);
    return (
      <div className="space-y-4">
        <Button variant="ghost" size="sm" className="min-h-11 lg:hidden" onClick={voltar}>
          <ArrowLeft className="mr-1.5 h-4 w-4" aria-hidden /> Voltar
        </Button>
        <div className="flex flex-col gap-3 sm:flex-row sm:items-start sm:justify-between">
          <div>
            <h2 className="text-lg font-semibold">
              {rotuloParte(caminho.parte)} · {rotuloEtapa(caminho.etapa)}
            </h2>
            <p className="text-sm text-muted-foreground">
              {segmento.nome} · {rotuloAudiencia(segmento.audiencia)}. {parteInfo?.ajuda}
            </p>
          </div>
          <div className="flex flex-wrap gap-2">
            <Button
              variant="outline"
              className="min-h-11 sm:min-h-9"
              onClick={() => onVerAmostra(segmento.slug)}
            >
              <Eye className="mr-1.5 h-4 w-4" aria-hidden /> Ver 20 mensagens de exemplo
            </Button>
            {podeEditar ? (
              <Button className="min-h-11 sm:min-h-9" onClick={() => abrirEditor(null)}>
                <Plus className="mr-1.5 h-4 w-4" aria-hidden /> Nova versão
              </Button>
            ) : null}
          </div>
        </div>
        {doNo.length === 0 ? (
          <EmptyDataState
            title="Nenhuma versão aqui ainda"
            description={
              podeEditar
                ? "Escreva a primeira versão desta parte. Quanto mais versões, menos repetidas ficam as mensagens."
                : "Quando alguém escrever versões para esta parte, elas aparecem aqui."
            }
            action={
              podeEditar ? (
                <Button className="min-h-11" onClick={() => abrirEditor(null)}>
                  <Plus className="mr-1.5 h-4 w-4" aria-hidden /> Escrever a primeira versão
                </Button>
              ) : undefined
            }
          />
        ) : (
          <>
            <ul className="space-y-3" aria-label="Versões desta parte">
              {doNo.map((peca) => (
                <li key={peca.id}>
                  <PecaCard
                    peca={peca}
                    empresaId={empresaId}
                    vencedora={vencedoras.has(peca.id)}
                    podeEditar={podeEditar}
                    onEditar={() => abrirEditor(peca)}
                    onHistorico={() => setHistorico(peca)}
                  />
                </li>
              ))}
            </ul>
            <ResultadosPecas pecas={doNo} vencedoras={vencedoras} />
          </>
        )}
      </div>
    );
  })();

  const mostrandoDetalheNoCelular = caminho.parte !== null;
  const outras =
    editor === null
      ? []
      : pecas
          .filter(
            (peca) =>
              peca.segmento === editor.alvo.segmento &&
              peca.etapa === editor.alvo.etapa &&
              peca.parte === editor.alvo.parte,
          )
          .map((peca) => ({ id: peca.id, texto: peca.texto }));

  return (
    <div className="grid gap-4 lg:grid-cols-[minmax(0,20rem)_minmax(0,1fr)]">
      <GlassCard className={cn("p-3", mostrandoDetalheNoCelular && "hidden lg:block")}>
        {arvoreLateral}
        {camadas}
      </GlassCard>
      <div className={cn("min-w-0", !mostrandoDetalheNoCelular && "hidden lg:block")}>
        {detalhe}
      </div>
      {editor ? (
        <EditorPeca
          key={editor.peca?.id ?? "nova"}
          empresaId={empresaId}
          alvo={editor.alvo}
          peca={editor.peca}
          outras={outras}
          onFechar={() => setEditor(null)}
        />
      ) : null}
      {historico ? (
        <HistoricoPeca
          empresaId={empresaId}
          userId={userId}
          peca={pecas.find((peca) => peca.id === historico.id) ?? historico}
          podeEditar={podeEditar}
          onFechar={() => setHistorico(null)}
        />
      ) : null}
    </div>
  );
}

function ResumoSegmento({
  segmento,
  onVerAmostra,
  semPecas,
}: {
  segmento: SegmentoRow;
  onVerAmostra: () => void;
  semPecas: boolean;
}) {
  return (
    <GlassCard className="space-y-3 p-4 sm:p-6">
      <h2 className="text-lg font-semibold">{segmento.nome}</h2>
      <p className="text-sm text-muted-foreground">
        {rotuloAudiencia(segmento.audiencia)}.{" "}
        {semPecas
          ? "Este segmento ainda não tem versões de mensagem; enquanto isso, os envios usam as mensagens gerais."
          : "Escolha uma etapa e uma parte para ver e editar as versões."}
      </p>
      <Button variant="outline" className="min-h-11 sm:min-h-9" onClick={onVerAmostra}>
        <Eye className="mr-1.5 h-4 w-4" aria-hidden /> Ver 20 mensagens de exemplo
      </Button>
    </GlassCard>
  );
}
