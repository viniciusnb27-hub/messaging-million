import { useEffect, useRef, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ChevronDown, ChevronRight, Lock, Pause, Play } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ConfirmAction, EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import {
  LOTE_UFS,
  SEGMENTO_LABEL,
  canPause,
  blockLabel,
  canPlay,
  controlLoteSerie,
  loteAgenteLabel,
  loteTamanhoDe,
  prepareLote,
  syncLoteOffered,
  fetchLotesOverview,
  groupLotes,
  type CidadeResumo,
  type LoteAction,
  type LoteSegmento,
  type SegmentoResumo,
} from "@/lib/eva/campaigns/campanhas-lotes";

const nf = new Intl.NumberFormat("pt-BR");
const SERIE_LABEL = {
  idle: "Parado",
  running: "Disparando",
  paused: "Pausado",
  completed: "Concluído",
} as const;
const SERIE_TONE = {
  idle: "neutral",
  running: "success",
  paused: "warning",
  completed: "info",
} as const;
const LOTE_LABEL: Record<string, string> = {
  pending: "Rascunho",
  running: "Disparando",
  paused: "Pausado",
  completed: "Concluído",
};

export function segmentoProgress(seg: SegmentoResumo): number {
  if (!seg.contatos) return 0;
  const done = seg.lotes.reduce((sum, l) => sum + Math.max(0, l.total - l.pending), 0);
  return Math.min(100, Math.round((100 * done) / seg.contatos));
}

type Run = (cidade: CidadeResumo, segmento: LoteSegmento, action: LoteAction) => void;

function SegmentoLinha({
  city,
  seg,
  canControl,
  enabled,
  busy,
  onRun,
}: {
  city: CidadeResumo;
  seg: SegmentoResumo;
  canControl: boolean;
  enabled: boolean;
  busy: boolean;
  onRun: Run;
}) {
  const label = SEGMENTO_LABEL[seg.segmento];
  const pct = segmentoProgress(seg);
  return (
    <div
      data-testid={`lote-${city.uf}-${city.cidade}-${seg.segmento}`}
      className="space-y-2 rounded-2xl border border-border/60 p-3"
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          <h4 className="font-semibold">{label}</h4>
          {seg.blocked ? (
            <StatusBadge tone="warning">
              <Lock className="mr-1 inline h-3 w-3" aria-hidden /> Não disparar ainda
            </StatusBadge>
          ) : (
            <StatusBadge tone={SERIE_TONE[seg.status]}>{SERIE_LABEL[seg.status]}</StatusBadge>
          )}
        </div>
        <div className="flex gap-2">
          <Button
            size="sm"
            className="min-h-11 sm:min-h-8"
            disabled={busy || !canPlay(seg, canControl && enabled)}
            aria-label={`Play ${label} ${city.cidade}`}
            onClick={() => onRun(city, seg.segmento, "start")}
          >
            <Play className="mr-1 h-4 w-4" aria-hidden /> Play
          </Button>
          <Button
            size="sm"
            variant="outline"
            className="min-h-11 sm:min-h-8"
            disabled={busy || !canPause(seg, canControl)}
            aria-label={`Pausar ${label} ${city.cidade}`}
            onClick={() => onRun(city, seg.segmento, "pause")}
          >
            <Pause className="mr-1 h-4 w-4" aria-hidden /> Pausa
          </Button>
          {seg.blocked && canControl ? (
            <ConfirmAction
              trigger={
                <Button size="sm" variant="ghost" className="min-h-11 sm:min-h-8" disabled={busy}>
                  Liberar
                </Button>
              }
              title={`Liberar ${label} em ${city.cidade}?`}
              description="Libera o botão de play. Nada é enviado até você apertar o play."
              confirmLabel="Liberar"
              onConfirm={() => onRun(city, seg.segmento, "unblock")}
            />
          ) : null}
        </div>
      </div>
      <Progress value={pct} className="h-2" aria-label={`Progresso ${label} ${city.cidade}`} />
      <p className="text-xs text-muted-foreground">
        Lote {seg.atual}/{seg.totalLotes} · {nf.format(seg.sent)} enviados ·{" "}
        {nf.format(seg.replied)} respostas · {nf.format(seg.optouts)} opt-outs
      </p>
      {seg.lastBlock ? <p className="text-xs text-warning">{blockLabel(seg.lastBlock)}</p> : null}
    </div>
  );
}

function CidadeCard({
  city,
  canControl,
  enabled,
  busy,
  teto,
  onRun,
}: {
  city: CidadeResumo;
  canControl: boolean;
  enabled: boolean;
  busy: boolean;
  /** Teto por lote quando a flag de públicos está ligada; vazio = sem aviso. */
  teto?: number;
  onRun: Run;
}) {
  const [open, setOpen] = useState(false);
  const Icon = open ? ChevronDown : ChevronRight;
  return (
    <div data-testid={`cidade-${city.uf}-${city.cidade}`}>
      <GlassCard className="space-y-3 p-4">
        <button
          type="button"
          className="flex min-h-11 w-full items-center justify-between gap-2 text-left"
          aria-expanded={open}
          onClick={() => setOpen((value) => !value)}
        >
          <span className="flex items-center gap-2 font-semibold">
            <Icon className="h-4 w-4" aria-hidden /> {city.cidade}
          </span>
          <span className="text-xs text-muted-foreground">
            {city.segmentos
              .map((s) => `${SEGMENTO_LABEL[s.segmento]} ${s.atual}/${s.totalLotes}`)
              .join(" · ")}
          </span>
        </button>
        {city.aviso ? (
          <p
            className="text-xs font-medium text-warning"
            data-testid={`aviso-${city.uf}-${city.cidade}`}
          >
            {city.aviso}
          </p>
        ) : city.ddd ? (
          <p className="text-xs text-muted-foreground">Envio só por chip com DDD {city.ddd}.</p>
        ) : null}
        <div className="grid gap-3 lg:grid-cols-3">
          {city.segmentos.map((seg) => (
            <SegmentoLinha
              key={seg.segmento}
              city={city}
              seg={seg}
              canControl={canControl}
              enabled={enabled}
              busy={busy}
              onRun={onRun}
            />
          ))}
        </div>
        {open ? (
          <div className="space-y-3 border-t border-border/40 pt-3">
            {city.segmentos.map((seg) => (
              <div key={seg.segmento} className="space-y-1">
                <h5 className="text-sm font-medium">{SEGMENTO_LABEL[seg.segmento]}: lotes</h5>
                <ul className="divide-y divide-border/40 text-sm">
                  {seg.lotes.map((lote) => (
                    <li
                      key={lote.id}
                      className="flex flex-wrap items-center justify-between gap-2 py-1.5"
                    >
                      <span>
                        Lote {String(lote.numero).padStart(2, "0")}
                        {loteAgenteLabel(lote) ? (
                          <span className="block text-xs text-muted-foreground">
                            {loteAgenteLabel(lote)}
                            {teto ? ` · até ${nf.format(teto)} contatos` : ""}
                          </span>
                        ) : null}
                      </span>
                      <span className="text-xs text-muted-foreground">
                        {nf.format(lote.sent)}/{nf.format(lote.total)} enviados ·{" "}
                        {nf.format(lote.replied)} respostas · {nf.format(lote.optouts)} opt-outs
                      </span>
                      <StatusBadge tone={lote.status === "running" ? "success" : "neutral"}>
                        {LOTE_LABEL[lote.status] ?? lote.status}
                      </StatusBadge>
                    </li>
                  ))}
                </ul>
              </div>
            ))}
          </div>
        ) : null}
      </GlassCard>
    </div>
  );
}

/** Abas por estado (PR, SC, RS); em cada uma, uma campanha por cidade com os segmentos e os lotes. */
export function CampaignLotesPanel({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const query = useQuery({
    queryKey: ["eva", "campaigns", "lotes", empresaId],
    queryFn: () => fetchLotesOverview(empresaId),
    refetchInterval: 15_000,
  });
  const control = useMutation({
    mutationFn: (input: Parameters<typeof controlLoteSerie>[0]) => controlLoteSerie(input),
    onSuccess: (_result, input) => {
      toast.success(
        input.action === "start"
          ? "Disparo iniciado."
          : input.action === "pause"
            ? "Disparo pausado."
            : "Segmento liberado.",
      );
      void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns", "lotes"] });
    },
    onError: () => toast.error("Não consegui concluir agora. Confira os avisos e tente de novo."),
  });

  // Lote gerado ao fim do anterior: a Diretoria com a tela aberta busca os contatos no Cofre.
  const filling = useRef(new Set<string>());
  const overviewData = query.data;
  useEffect(() => {
    if (!overviewData?.sequenceEnabled || !overviewData.canControl) return;
    for (const lote of overviewData.lotes) {
      if (filling.current.has(lote.id)) continue;
      const task = lote.fillPending
        ? () => prepareLote(lote, overviewData.lotes, { tamanho: loteTamanhoDe(overviewData) })
        : (lote.unmarked ?? 0) > 0 && lote.status !== "pending"
          ? () => syncLoteOffered(lote.id)
          : null;
      if (!task) continue;
      filling.current.add(lote.id);
      void task()
        .catch(() => toast.error("Não consegui buscar os contatos do próximo lote agora."))
        .finally(() => {
          filling.current.delete(lote.id);
          void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns", "lotes"] });
        });
    }
  }, [overviewData, queryClient]);

  if (query.isLoading) return <LoadingState rows={3} label="Carregando campanhas por cidade" />;
  if (query.error || !query.data) return <ErrorDataState onRetry={() => void query.refetch()} />;

  const overview = query.data;
  const grouped = groupLotes(overview);
  if (grouped.size === 0)
    return (
      <EmptyDataState
        title="Nenhum lote por cidade ainda"
        description="Os lotes aparecem aqui quando as campanhas por cidade forem criadas."
      />
    );
  const run: Run = (city, segmento, action) =>
    control.mutate({ empresaId, uf: city.uf, cidade: city.cidade, segmento, action });
  const known: readonly string[] = LOTE_UFS;
  const ufs = [...known, ...[...grouped.keys()].filter((uf) => !known.includes(uf))];

  return (
    <div className="space-y-3">
      <Tabs defaultValue={ufs.find((uf) => grouped.has(uf)) ?? "PR"}>
        <TabsList>
          {ufs.map((uf) => (
            <TabsTrigger key={uf} value={uf} className="min-h-11 sm:min-h-8">
              {uf} ({grouped.get(uf)?.length ?? 0})
            </TabsTrigger>
          ))}
        </TabsList>
        {ufs.map((uf) => (
          <TabsContent key={uf} value={uf} className="mt-4 space-y-3">
            {(grouped.get(uf) ?? []).length === 0 ? (
              <EmptyDataState
                title={`Nenhuma cidade em ${uf}`}
                description="Ainda sem campanhas neste estado."
              />
            ) : (
              (grouped.get(uf) ?? []).map((city) => (
                <CidadeCard
                  key={city.cidade}
                  city={city}
                  canControl={overview.canControl}
                  enabled={overview.sequenceEnabled}
                  busy={control.isPending}
                  teto={overview.publicosEnabled ? loteTamanhoDe(overview) : undefined}
                  onRun={run}
                />
              ))
            )}
          </TabsContent>
        ))}
      </Tabs>
    </div>
  );
}
