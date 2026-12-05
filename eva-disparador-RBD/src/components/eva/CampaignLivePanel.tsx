import { useQuery } from "@tanstack/react-query";
import { Activity, CheckCircle2, MessageCircle, ShieldAlert, UserX, XCircle } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Progress } from "@/components/ui/progress";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { formatChipPhone } from "@/lib/inboxPresentation";
import {
  campaignLiveQueryKey,
  fetchCampaignLive,
  formatDuration,
  formatFinish,
  summarizeLive,
} from "@/lib/eva/campaign-launch-client";
import { CampaignSegmentsPanel } from "@/components/eva/campaigns/CampaignSegmentsPanel";
import {
  liveSegments,
  useCampaignSegmentControl,
} from "@/components/eva/campaigns/campaign-segments-types";

const timeOf = (iso: string | null) =>
  iso
    ? new Date(iso).toLocaleTimeString("pt-BR", {
        timeZone: "America/Sao_Paulo",
        hour: "2-digit",
        minute: "2-digit",
      })
    : "—";

/** Painel de envio ao vivo: atualiza a cada 10 s enquanto a campanha roda. */
export function CampaignLivePanel({ campaignId }: { campaignId: string }) {
  const live = useQuery({
    queryKey: campaignLiveQueryKey(campaignId),
    queryFn: () => fetchCampaignLive(campaignId),
    refetchInterval: (query) =>
      liveSegments(query.state.data).length > 0
        ? 15_000
        : query.state.data?.status === "running"
          ? 10_000
          : 60_000,
    refetchIntervalInBackground: false,
  });
  const segmentControl = useCampaignSegmentControl(campaignId);

  if (live.isLoading) return null;
  if (live.error || !live.data) {
    return (
      <Card>
        <CardContent className="py-4 text-sm text-muted-foreground">
          Painel ao vivo indisponível agora (não é zero).
        </CardContent>
      </Card>
    );
  }

  const data = live.data;
  const totals = data.totals;
  const summary = summarizeLive(data);
  const tiles = [
    {
      label: "Enviados",
      value: `${totals.sent} de ${totals.total}`,
      icon: CheckCircle2,
      tone: "text-success",
    },
    {
      label: "Respostas",
      value: `${totals.replied} (${summary.replyRate}%)`,
      icon: MessageCircle,
      tone: "text-info",
    },
    {
      label: "Opt-out",
      value: data.launch ? `${totals.optOut} de ${data.launch.optoutLimit}` : String(totals.optOut),
      icon: UserX,
      tone: totals.optOut ? "text-warning" : "text-muted-foreground",
    },
    {
      label: "Falhas",
      value: String(totals.failed + totals.unknown),
      icon: XCircle,
      tone: "text-destructive",
    },
    {
      label: "Na fila",
      value: String(summary.remaining),
      icon: Activity,
      tone: "text-muted-foreground",
    },
  ];

  const segments = liveSegments(data);

  return (
    <div className="space-y-4">
      {segments.length > 0 ? (
        <CampaignSegmentsPanel
          segments={segments}
          onControl={segmentControl.onControl}
          busy={segmentControl.busy}
        />
      ) : null}
      <Card>
        <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-2">
          <div>
            <CardTitle className="text-base">Envio ao vivo</CardTitle>
            <p className="mt-1 text-xs text-muted-foreground">
              1 mensagem a cada {formatDuration(data.paceSeconds)} · {data.connectedChips} chip(s)
              conectado(s)
              {data.status === "running" ? ` · término ≈ ${formatFinish(summary.finish)}` : ""}
            </p>
          </div>
          <Badge variant="outline">atualizado {timeOf(data.generatedAt)}</Badge>
        </CardHeader>
        <CardContent className="space-y-4">
          {data.pauseCode === "optout_spike" ? (
            <div className="flex items-start gap-2 rounded-md border border-warning/40 bg-warning/10 px-3 py-2 text-sm text-warning dark:text-warning">
              <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{data.errorMessage ?? "Pausada porque os opt-outs chegaram ao limite."}</span>
            </div>
          ) : null}
          <Progress value={summary.progress} className="h-2" aria-label="Progresso do envio" />
          <dl className="grid grid-cols-2 gap-3 sm:grid-cols-5">
            {tiles.map((tile) => (
              <div key={tile.label} className="rounded-lg border p-3">
                <dt className="flex items-center gap-1 text-xs text-muted-foreground">
                  <tile.icon className={`h-3.5 w-3.5 ${tile.tone}`} /> {tile.label}
                </dt>
                <dd className="text-lg font-semibold">{tile.value}</dd>
              </div>
            ))}
          </dl>
          <div className="overflow-x-auto rounded-lg border">
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>Chip</TableHead>
                  <TableHead>Status</TableHead>
                  <TableHead className="text-right">Enviados</TableHead>
                  <TableHead className="text-right">Respostas</TableHead>
                  <TableHead className="text-right">Opt-out</TableHead>
                  <TableHead className="text-right">Falhas</TableHead>
                  <TableHead className="text-right">Hoje</TableHead>
                  <TableHead>Último envio</TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {data.chips.map((chip) => (
                  <TableRow key={chip.deviceId}>
                    <TableCell className="text-sm">
                      {chip.name ?? "Chip sem nome"}
                      {chip.phoneNumber ? (
                        <span className="block text-xs text-muted-foreground">
                          {formatChipPhone(chip.phoneNumber)}
                        </span>
                      ) : null}
                    </TableCell>
                    <TableCell>
                      {chip.connected ? (
                        <Badge className="bg-success/15 text-success">Conectado</Badge>
                      ) : (
                        <Badge className="bg-destructive/15 text-destructive">Fora do ar</Badge>
                      )}
                    </TableCell>
                    <TableCell className="text-right">{chip.sent}</TableCell>
                    <TableCell className="text-right">{chip.replied}</TableCell>
                    <TableCell className="text-right">{chip.optOut}</TableCell>
                    <TableCell className="text-right">{chip.failed}</TableCell>
                    <TableCell className="text-right">{chip.sentToday}</TableCell>
                    <TableCell className="text-xs">{timeOf(chip.lastSentAt)}</TableCell>
                  </TableRow>
                ))}
              </TableBody>
            </Table>
          </div>
        </CardContent>
      </Card>
    </div>
  );
}
