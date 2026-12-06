import { useState } from "react";
import { Link } from "react-router-dom";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { ArrowLeft, Gauge, List, Pause, Play } from "lucide-react";
import { toast } from "sonner";
import { evaRpc } from "@/integrations/supabase/rpc";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Progress } from "@/components/ui/progress";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ConfirmAction } from "@/components/eva/ds";
import { cn } from "@/lib/utils";
import {
  campaignLiveQueryKey,
  fetchCampaignLive,
  formatFinish,
  summarizeLive,
} from "@/lib/eva/campaign-launch-client";
import {
  looseDb,
  pauseCampaign,
  setCampaignPace,
  type CampaignMetricRow,
} from "@/lib/eva/campaigns/campaign-actions-client";
import {
  SIMPLE_STATUS_TONE,
  canArchive,
  explainCampaignActionError,
  formatCount,
  simpleStatus,
  statusLabel,
  type CampaignKind,
} from "@/lib/eva/campaigns/campaign-home";
import {
  PACE_OPTIONS,
  WEEKDAYS,
  paceByKey,
  paceKeyFor,
  SEND_WINDOW_MAX,
  SEND_WINDOW_MIN,
  validWindow,
  type PaceKey,
} from "@/lib/eva/campaigns/campaign-wizard";
import { ArchiveCampaignButton } from "./ArchiveCampaignButton";
import { CampaignLaunchReview } from "./CampaignLaunchReview";
import { CampaignOfficialChannelCard } from "./CampaignOfficialChannelCard";
import { CampaignSegmentsPanel } from "./CampaignSegmentsPanel";
import { liveSegments, useCampaignSegmentControl } from "./campaign-segments-types";

type DetailRow = {
  id: string;
  name: string;
  status: string;
  scheduled_at: string | null;
  interval_seconds: number | null;
  send_window_start: string | null;
  send_window_end: string | null;
  send_weekdays: number[] | null;
  total_contacts: number | null;
};

const hhmm = (value: string | null | undefined, fallback: string) =>
  (value ?? fallback).slice(0, 5);

async function fetchDetail(campaignId: string) {
  const db = looseDb;
  const { data, error } = await db
    .from("blast_campaigns")
    .select(
      "id, name, status, scheduled_at, interval_seconds, send_window_start, send_window_end, send_weekdays, total_contacts",
    )
    .eq("id", campaignId)
    .maybeSingle();
  if (error) throw error;
  const { data: metrics } = await evaRpc("eva_blast_campaign_metrics", {
    p_campaign_ids: [campaignId],
  });
  return {
    row: data as DetailRow | null,
    metrics: ((metrics ?? []) as CampaignMetricRow[])[0],
  };
}

/** Campanha aberta: números ao vivo, pausar, retomar, mudar ritmo e arquivar. */
export function CampaignDetail({
  campaignId,
  kind,
  onBack,
}: {
  campaignId: string;
  kind: CampaignKind;
  onBack: () => void;
}) {
  const queryClient = useQueryClient();
  const [showReview, setShowReview] = useState(false);
  const [paceOpen, setPaceOpen] = useState(false);

  const detail = useQuery({
    queryKey: ["eva", "campaigns", "detail", campaignId],
    queryFn: () => fetchDetail(campaignId),
    enabled: kind === "whatsapp",
    refetchInterval: 15_000,
  });
  const live = useQuery({
    queryKey: campaignLiveQueryKey(campaignId),
    queryFn: () => fetchCampaignLive(campaignId),
    enabled: kind === "whatsapp",
    refetchInterval: (query) =>
      liveSegments(query.state.data).length > 0
        ? 15_000
        : query.state.data?.status === "running"
          ? 10_000
          : 60_000,
  });
  const segmentControl = useCampaignSegmentControl(campaignId);
  const segments = liveSegments(live.data);

  const refresh = () => {
    void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns"] });
    void queryClient.invalidateQueries({ queryKey: campaignLiveQueryKey(campaignId) });
  };

  const pause = useMutation({
    mutationFn: () => pauseCampaign(campaignId),
    onSuccess: () => {
      toast.success("Campanha pausada.");
      refresh();
    },
    onError: (error) => toast.error(explainCampaignActionError(error)),
  });

  if (kind === "email") {
    return (
      <div className="space-y-4">
        <Button variant="ghost" onClick={onBack} className="-ml-2">
          <ArrowLeft className="mr-2 h-4 w-4" /> Campanhas
        </Button>
        <GlassCard className="space-y-3 p-5">
          <p className="text-sm text-muted-foreground">
            Campanha de e-mail guardada. O envio por e-mail está fora do menu nesta versão; se não
            for usar, arquive pela lista.
          </p>
        </GlassCard>
      </div>
    );
  }

  const row = detail.data?.row;
  if (detail.isLoading) {
    return <GlassCard className="h-48 animate-pulse" as="div" />;
  }
  if (!row) {
    return (
      <div className="space-y-4">
        <Button variant="ghost" onClick={onBack} className="-ml-2">
          <ArrowLeft className="mr-2 h-4 w-4" /> Campanhas
        </Button>
        <GlassCard className="p-5 text-sm">Campanha não encontrada.</GlassCard>
      </div>
    );
  }

  const listRow = { kind, status: row.status, scheduledAt: row.scheduled_at };
  const simple = simpleStatus(listRow);
  const totals = live.data?.totals;
  const summary = live.data ? summarizeLive(live.data) : null;
  const sent = totals?.sent ?? Number(detail.data?.metrics?.sent ?? 0);
  const total = Math.max(totals?.total ?? Number(row.total_contacts ?? 0), sent);
  const replies = totals?.replied ?? Number(detail.data?.metrics?.replies ?? 0);
  const sales = Number(detail.data?.metrics?.closed_customers ?? 0);
  const progress = summary?.progress ?? (total ? Math.round((sent / total) * 100) : 0);
  const stopped = row.status === "pending" || row.status === "paused";

  const tiles = [
    { label: "Enviadas", value: `${formatCount(sent)} de ${formatCount(total)}` },
    {
      label: "Respostas",
      value: `${formatCount(replies)}${sent ? ` (${Math.round((replies / sent) * 100)}%)` : ""}`,
    },
    { label: "Vendas", value: formatCount(sales) },
    { label: "Pediram para sair", value: formatCount(totals?.optOut ?? 0) },
  ];

  return (
    <div className="space-y-4">
      <Button variant="ghost" onClick={onBack} className="-ml-2">
        <ArrowLeft className="mr-2 h-4 w-4" /> Campanhas
      </Button>

      <GlassCard className="space-y-5 p-4 sm:p-6">
        <div className="flex flex-col gap-2 sm:flex-row sm:items-start sm:justify-between">
          <div className="min-w-0">
            <h1 className="break-words text-xl font-semibold sm:text-2xl">{row.name}</h1>
            <p className="text-sm text-muted-foreground">WhatsApp</p>
          </div>
          <StatusBadge tone={SIMPLE_STATUS_TONE[simple]}>{statusLabel(listRow)}</StatusBadge>
        </div>

        <dl className="grid grid-cols-2 gap-3 lg:grid-cols-4">
          {tiles.map((tile) => (
            <div key={tile.label} className="rounded-2xl border border-border/60 p-3">
              <dt className="text-xs text-muted-foreground">{tile.label}</dt>
              <dd className="text-lg font-semibold">{tile.value}</dd>
            </div>
          ))}
        </dl>

        <div className="space-y-1">
          <Progress value={progress} className="h-2.5" aria-label="Progresso do envio" />
          <p className="text-xs text-muted-foreground">
            {progress}% enviado
            {row.status === "running" && summary
              ? ` · termina ${formatFinish(summary.finish)}`
              : ""}
          </p>
        </div>

        <div className="grid gap-2 sm:flex sm:flex-wrap">
          {row.status === "running" ? (
            <ConfirmAction
              trigger={
                <Button variant="outline" className="w-full sm:w-auto" disabled={pause.isPending}>
                  <Pause className="mr-2 h-4 w-4" /> Pausar
                </Button>
              }
              title="Pausar a campanha?"
              description="Nenhuma mensagem nova sai até você retomar. As já enviadas continuam valendo."
              confirmLabel="Pausar campanha"
              onConfirm={() => pause.mutate()}
            />
          ) : null}
          {stopped ? (
            <Button className="w-full sm:w-auto" onClick={() => setShowReview((value) => !value)}>
              <Play className="mr-2 h-4 w-4" />
              {row.status === "paused" ? "Retomar" : "Revisar e iniciar"}
            </Button>
          ) : null}
          {row.status === "running" || stopped ? (
            <Button
              variant="outline"
              className="w-full sm:w-auto"
              onClick={() => setPaceOpen(true)}
            >
              <Gauge className="mr-2 h-4 w-4" /> Mudar ritmo
            </Button>
          ) : null}
          <Button asChild variant="ghost" className="w-full sm:w-auto">
            <Link to={`/blasts/${row.id}`}>
              <List className="mr-2 h-4 w-4" /> Ver contatos
            </Link>
          </Button>
          {canArchive(listRow) ? (
            <ArchiveCampaignButton
              campaignId={row.id}
              kind="whatsapp"
              name={row.name}
              onArchived={() => {
                refresh();
                onBack();
              }}
            />
          ) : null}
        </div>
      </GlassCard>

      {segments.length > 0 ? (
        <CampaignSegmentsPanel
          segments={segments}
          onControl={segmentControl.onControl}
          busy={segmentControl.busy}
        />
      ) : null}

      <CampaignOfficialChannelCard campaignId={row.id} stopped={stopped} />

      {stopped && showReview ? (
        <GlassCard className="p-4 sm:p-6">
          <CampaignLaunchReview
            campaignId={row.id}
            campaignName={row.name}
            onLaunched={() => {
              setShowReview(false);
              refresh();
            }}
          />
        </GlassCard>
      ) : null}

      <PaceDialog
        open={paceOpen}
        onOpenChange={setPaceOpen}
        row={row}
        running={row.status === "running"}
        onPause={() => pause.mutate()}
        onSaved={refresh}
      />
    </div>
  );
}

function PaceDialog({
  open,
  onOpenChange,
  row,
  running,
  onPause,
  onSaved,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  row: DetailRow;
  running: boolean;
  onPause: () => void;
  onSaved: () => void;
}) {
  const [pace, setPace] = useState<PaceKey>(paceKeyFor(row.interval_seconds ?? 90));
  const [start, setStart] = useState(hhmm(row.send_window_start, "09:00"));
  const [end, setEnd] = useState(hhmm(row.send_window_end, "18:00"));
  const [days, setDays] = useState<number[]>(
    row.send_weekdays?.length ? row.send_weekdays : [1, 2, 3, 4, 5],
  );
  const save = useMutation({
    mutationFn: () =>
      setCampaignPace({
        campaignId: row.id,
        intervalSeconds: paceByKey(pace).intervalSeconds,
        windowStart: start,
        windowEnd: end,
        weekdays: days,
        reason: "Ritmo ajustado pela Diretoria na tela Campanhas",
      }),
    onSuccess: () => {
      toast.success("Ritmo salvo. Vale quando a campanha for retomada.");
      onOpenChange(false);
      onSaved();
    },
    onError: (error) => toast.error(explainCampaignActionError(error)),
  });

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
        <DialogHeader>
          <DialogTitle>Mudar ritmo</DialogTitle>
          <DialogDescription>
            {running
              ? "Para mudar o ritmo, pause a campanha. Depois é só retomar."
              : "O novo ritmo vale quando a campanha começar ou for retomada."}
          </DialogDescription>
        </DialogHeader>
        {running ? (
          <DialogFooter>
            <Button
              onClick={() => {
                onPause();
              }}
            >
              <Pause className="mr-2 h-4 w-4" /> Pausar agora
            </Button>
          </DialogFooter>
        ) : (
          <div className="space-y-4">
            <div className="grid gap-2">
              {PACE_OPTIONS.map((option) => (
                <button
                  key={option.key}
                  type="button"
                  aria-pressed={pace === option.key}
                  onClick={() => setPace(option.key)}
                  className={cn(
                    "rounded-2xl border p-3 text-left",
                    pace === option.key ? "border-primary bg-primary/5" : "border-border/60",
                  )}
                >
                  <span className="block font-semibold">{option.label}</span>
                  <span className="block text-xs text-muted-foreground">{option.hint}</span>
                </button>
              ))}
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-1">
                <Label htmlFor="pace-start" className="text-xs text-muted-foreground">
                  Das
                </Label>
                <Input
                  id="pace-start"
                  type="time"
                  min={SEND_WINDOW_MIN}
                  max={SEND_WINDOW_MAX}
                  value={start}
                  onChange={(e) => setStart(e.target.value)}
                />
              </div>
              <div className="space-y-1">
                <Label htmlFor="pace-end" className="text-xs text-muted-foreground">
                  Até
                </Label>
                <Input
                  id="pace-end"
                  type="time"
                  min={SEND_WINDOW_MIN}
                  max={SEND_WINDOW_MAX}
                  value={end}
                  onChange={(e) => setEnd(e.target.value)}
                />
              </div>
            </div>
            <div className="flex flex-wrap gap-1.5" role="group" aria-label="Dias de envio">
              {WEEKDAYS.map((day) => {
                const on = days.includes(day.iso);
                return (
                  <button
                    key={day.iso}
                    type="button"
                    aria-pressed={on}
                    onClick={() =>
                      setDays(
                        on ? days.filter((value) => value !== day.iso) : [...days, day.iso].sort(),
                      )
                    }
                    className={cn(
                      "min-w-[3rem] rounded-full border px-3 py-1.5 text-sm",
                      on ? "border-primary bg-primary text-primary-foreground" : "border-border/60",
                    )}
                  >
                    {day.short}
                  </button>
                );
              })}
            </div>
            <DialogFooter className="gap-2">
              <Button variant="outline" onClick={() => onOpenChange(false)}>
                Cancelar
              </Button>
              <Button
                disabled={save.isPending || !validWindow(start, end) || days.length === 0}
                onClick={() => save.mutate()}
              >
                Salvar ritmo
              </Button>
            </DialogFooter>
          </div>
        )}
      </DialogContent>
    </Dialog>
  );
}
