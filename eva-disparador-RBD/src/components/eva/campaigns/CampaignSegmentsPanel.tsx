import { Pause, Play } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { GlassCard, StatusBadge } from "@/components/eva";
import { ConfirmAction } from "@/components/eva/ds";
import type {
  CampaignSegmentAction,
  CampaignSegmentControl,
  CampaignSegmentKey,
  CampaignSegmentLive,
  CampaignSegmentStatus,
  CampaignSegmentTarget,
} from "./campaign-segments-types";

const ORDER: CampaignSegmentKey[] = ["mei", "b2b", "restaurante"];
const LABEL: Record<CampaignSegmentKey, string> = {
  mei: "MEI",
  b2b: "B2B Empresa",
  restaurante: "Restaurante",
};
const STATUS_LABEL: Record<CampaignSegmentStatus, string> = {
  idle: "Parado",
  running: "Disparando",
  paused: "Pausado",
  completed: "Concluído",
};
const STATUS_TONE = {
  idle: "neutral",
  running: "success",
  paused: "warning",
  completed: "info",
} as const;

const nf = new Intl.NumberFormat("pt-BR");

export function segmentProgress(seg: CampaignSegmentLive) {
  if (typeof seg.progress === "number") return Math.min(100, Math.max(0, seg.progress));
  if (!seg.total) return 0;
  return Math.round((100 * (seg.total - seg.pending - seg.processing)) / seg.total);
}

/** "Z sem WhatsApp" quando a checagem do envio descartou contatos; vazio caso contrário. */
export function noWhatsappLabel(seg: Pick<CampaignSegmentLive, "noWhatsapp">) {
  const count = Number(seg.noWhatsapp ?? 0);
  return count > 0 ? `${nf.format(count)} sem WhatsApp` : "";
}

const canStartSegment = (seg: CampaignSegmentLive) =>
  (seg.status === "idle" || seg.status === "paused") && seg.pending > 0;

function startDescription(targets: CampaignSegmentLive[]) {
  const pending = targets.reduce((sum, seg) => sum + seg.pending, 0);
  return `${nf.format(pending)} contato(s) vão receber a abertura pelo WhatsApp, no ritmo da campanha. Você pode pausar quando quiser.`;
}

/** Cartões por segmento (MEI, B2B, Restaurante) com barra 0–100% e Iniciar/Pausar. */
export function CampaignSegmentsPanel({
  segments,
  onControl,
  busy = false,
}: {
  segments: CampaignSegmentLive[];
  onControl: CampaignSegmentControl;
  busy?: boolean;
}) {
  const cards = ORDER.map((key) => segments.find((seg) => seg.segmento === key)).filter(
    (seg): seg is CampaignSegmentLive => Boolean(seg),
  );
  if (cards.length === 0) return null;

  const run = async (target: CampaignSegmentTarget, action: CampaignSegmentAction) => {
    try {
      await onControl(target, action);
      toast.success(action === "start" ? "Disparo iniciado." : "Disparo pausado.");
    } catch {
      toast.error("Não consegui concluir agora. Tente novamente.");
    }
  };

  const startable = cards.filter(canStartSegment);
  const running = cards.filter((seg) => seg.status === "running");

  return (
    <GlassCard className="space-y-4 p-4 sm:p-6">
      <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
        <div>
          <h2 className="text-base font-semibold">Segmentos</h2>
          <p className="text-sm text-muted-foreground">
            Inicie um de cada vez ou todos juntos. Os chips são os da campanha.
          </p>
        </div>
        <div className="grid gap-2 sm:flex">
          <ConfirmAction
            trigger={
              <Button
                className="min-h-11 w-full sm:w-auto"
                disabled={busy || startable.length === 0}
              >
                <Play className="mr-2 h-4 w-4" /> Iniciar todos
              </Button>
            }
            title="Iniciar todos os segmentos?"
            description={startDescription(startable)}
            confirmLabel="Iniciar todos"
            onConfirm={() => void run("all", "start")}
          />
          <Button
            variant="outline"
            className="min-h-11 w-full sm:w-auto"
            disabled={busy || running.length === 0}
            onClick={() => void run("all", "pause")}
          >
            <Pause className="mr-2 h-4 w-4" /> Pausar todos
          </Button>
        </div>
      </div>

      <div className="grid gap-3 lg:grid-cols-3">
        {cards.map((seg) => {
          const pct = segmentProgress(seg);
          const remaining = seg.pending + seg.processing;
          const done = Math.max(0, seg.total - remaining);
          const label = LABEL[seg.segmento];
          return (
            <div
              key={seg.segmento}
              data-testid={`segment-${seg.segmento}`}
              className="space-y-3 rounded-2xl border border-border/60 p-4"
            >
              <div className="flex items-center justify-between gap-2">
                <h3 className="font-semibold">{label}</h3>
                <StatusBadge tone={STATUS_TONE[seg.status]}>{STATUS_LABEL[seg.status]}</StatusBadge>
              </div>
              <Progress
                value={pct}
                className="h-2.5"
                aria-label={`Progresso do disparo ${label}`}
                aria-valuenow={pct}
                aria-valuetext={`${pct}%`}
              />
              <p className="text-sm">
                <span className="font-semibold">{pct}%</span>
                <span className="text-muted-foreground">
                  {" "}
                  · {nf.format(done)} disparados · {nf.format(remaining)} faltam
                </span>
              </p>
              <p className="text-xs text-muted-foreground">
                {nf.format(seg.total)} contatos · {nf.format(seg.replied)} respostas ·{" "}
                {nf.format(seg.failed)} falhas
                {noWhatsappLabel(seg) ? ` · ${noWhatsappLabel(seg)}` : ""}
              </p>
              {seg.status === "running" ? (
                <Button
                  variant="outline"
                  className="min-h-11 w-full"
                  disabled={busy}
                  aria-label={`Pausar ${label}`}
                  onClick={() => void run(seg.segmento, "pause")}
                >
                  <Pause className="mr-2 h-4 w-4" /> Pausar
                </Button>
              ) : seg.status === "completed" ? null : (
                <ConfirmAction
                  trigger={
                    <Button
                      className="min-h-11 w-full"
                      disabled={busy || !canStartSegment(seg)}
                      aria-label={`${seg.status === "paused" ? "Retomar" : "Iniciar"} ${label}`}
                    >
                      <Play className="mr-2 h-4 w-4" />
                      {seg.status === "paused" ? "Retomar" : "Iniciar"}
                    </Button>
                  }
                  title={`Iniciar o disparo de ${label}?`}
                  description={startDescription([seg])}
                  confirmLabel="Iniciar"
                  onConfirm={() => void run(seg.segmento, "start")}
                />
              )}
            </div>
          );
        })}
      </div>
    </GlassCard>
  );
}
