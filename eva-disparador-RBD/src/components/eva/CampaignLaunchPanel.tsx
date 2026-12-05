import { useState } from "react";
import { Link } from "react-router-dom";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  AlertTriangle,
  CheckCircle2,
  Clock,
  Info,
  MessageSquareText,
  Rocket,
  ShieldAlert,
  Smartphone,
  Users,
} from "lucide-react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { formatChipPhone } from "@/lib/inboxPresentation";
import {
  campaignLaunchQueryKey,
  canLaunch,
  checkActionHref,
  describePace,
  fetchLaunchPreview,
  formatFinish,
  launchCampaign,
  launchSummary,
  previewFinish,
  renderMessagePreview,
  replyScopeLabel,
  type LaunchCheck,
  type LaunchChip,
} from "@/lib/eva/campaign-launch-client";
import { describeError } from "@/lib/eva/conversation-errors";
import { CampaignMessageEditor } from "@/components/eva/campaigns/CampaignMessageEditor";

const levelStyle: Record<LaunchCheck["level"], string> = {
  block: "border-destructive/40 bg-destructive/10 text-destructive",
  warning: "border-warning/40 bg-warning/10 text-warning dark:text-warning",
  info: "border-info/30 bg-info/10 text-info dark:text-info",
};
const levelIcon = { block: ShieldAlert, warning: AlertTriangle, info: Info } as const;

function CheckRow({ check }: { check: LaunchCheck }) {
  const Icon = levelIcon[check.level];
  const href = checkActionHref(check);
  return (
    <li
      className={`flex items-start gap-2 rounded-md border px-3 py-2 text-sm ${levelStyle[check.level]}`}
    >
      <Icon className="mt-0.5 h-4 w-4 shrink-0" />
      <span className="flex-1">{check.message}</span>
      {href ? (
        <Link to={href} className="shrink-0 text-xs font-medium underline">
          {check.code === "chip_offline" ? "Reconectar por QR" : "Resolver"}
        </Link>
      ) : null}
    </li>
  );
}

function ChipLine({ chip }: { chip: LaunchChip }) {
  return (
    <li className="flex flex-wrap items-center gap-2 rounded-md border px-3 py-2 text-sm">
      <Smartphone className="h-4 w-4 text-muted-foreground" />
      <span className="font-medium">{chip.name ?? "Chip sem nome"}</span>
      {chip.phoneNumber ? (
        <span className="text-xs text-muted-foreground">{formatChipPhone(chip.phoneNumber)}</span>
      ) : null}
      {chip.sends ? (
        <Badge className="bg-success/15 text-success">Envia</Badge>
      ) : chip.connected ? (
        <Badge variant="outline">Não dispara{chip.stage ? ` (${chip.stage})` : ""}</Badge>
      ) : (
        <Badge className="bg-destructive/15 text-destructive">Fora do ar</Badge>
      )}
      <Badge
        variant="outline"
        className={chip.replyScope ? "" : "border-destructive/50 text-destructive"}
      >
        {replyScopeLabel(chip.replyScope)}
      </Badge>
      {chip.sends ? (
        <span className="ml-auto text-xs text-muted-foreground">
          hoje {chip.sentToday}/{chip.dailyLimit} · cabe {chip.remainingToday}
        </span>
      ) : !chip.connected ? (
        <Link
          to={`/devices?reconectar=${encodeURIComponent(chip.deviceId)}`}
          className="ml-auto text-xs font-medium underline"
        >
          Reconectar por QR
        </Link>
      ) : null}
    </li>
  );
}

/**
 * Aprovar e disparar: tudo que o dono precisa ver numa tela e um botão. O banco refaz as
 * checagens no clique; se algo mudou (chip caiu, opt-out subiu), nada sai.
 */
export function CampaignLaunchPanel({
  campaignId,
  onLaunched,
}: {
  campaignId: string;
  onLaunched?: () => void;
}) {
  const queryClient = useQueryClient();
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [reviewedOptouts, setReviewedOptouts] = useState(0);
  const [reason, setReason] = useState("Aprovado pelo dono na tela da campanha");

  const preview = useQuery({
    queryKey: campaignLaunchQueryKey(campaignId),
    queryFn: () => fetchLaunchPreview(campaignId),
    refetchInterval: 20_000,
    refetchOnWindowFocus: true,
  });

  const launch = useMutation({
    mutationFn: () => launchCampaign({ campaignId, expectedOptouts: reviewedOptouts, reason }),
    onSuccess: (receipt) => {
      toast.success(
        receipt.replayed
          ? "Esta campanha já estava disparada."
          : `Campanha disparada: ${receipt.pendingContacts ?? ""} contatos por ${receipt.sendingChips} chip(s).`,
      );
      setConfirmOpen(false);
      onLaunched?.();
    },
    onError: (error) => {
      toast.error(describeError(error, "Nada foi enviado."));
      setConfirmOpen(false);
    },
    onSettled: () =>
      queryClient.invalidateQueries({ queryKey: campaignLaunchQueryKey(campaignId) }),
  });

  if (preview.isLoading) {
    return (
      <Card>
        <CardContent className="py-6 text-sm text-muted-foreground">
          Conferindo a campanha…
        </CardContent>
      </Card>
    );
  }
  if (preview.error || !preview.data) {
    return (
      <Card>
        <CardContent className="py-6 text-sm text-destructive">
          {describeError(preview.error, "Não foi possível conferir a campanha.")}
        </CardContent>
      </Card>
    );
  }

  const data = preview.data;
  const ready = canLaunch(data);
  const finish = previewFinish(data);
  const blocks = data.checks.filter((check) => check.level === "block");
  const others = data.checks.filter((check) => check.level !== "block");
  const message = data.messages[0]
    ? renderMessagePreview(data.messages[0], data.agent)
    : "O agente não tem mensagem configurada.";

  return (
    <Card className="border-primary/30">
      <CardHeader className="flex flex-row flex-wrap items-center justify-between gap-2">
        <div>
          <CardTitle className="text-base">Aprovar e disparar</CardTitle>
          <p className="mt-1 text-xs text-muted-foreground">
            Confira o que vai sair. O banco confere tudo de novo na hora do clique.
          </p>
        </div>
        {blocks.length ? (
          <Badge className="bg-destructive/15 text-destructive">
            {blocks.length} bloqueio{blocks.length > 1 ? "s" : ""}
          </Badge>
        ) : (
          <Badge className="bg-success/15 text-success">Pronta para disparar</Badge>
        )}
      </CardHeader>
      <CardContent className="space-y-4">
        <div className="rounded-lg border bg-muted/30 p-3">
          <p className="mb-1 flex items-center gap-2 text-xs font-medium text-muted-foreground">
            <MessageSquareText className="h-3.5 w-3.5" /> O que vai sair (exemplo para “Maria”)
          </p>
          <p className="whitespace-pre-wrap text-sm">{message}</p>
          {data.messages.length > 1 ? (
            <p className="mt-1 text-xs text-muted-foreground">
              + {data.messages.length - 1} variação(ões) sorteadas por contato
            </p>
          ) : null}
          {data.agent.id ? (
            <CampaignMessageEditor
              campaignId={campaignId}
              agentId={data.agent.id}
              messages={data.messages}
            />
          ) : null}
        </div>

        <dl className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          <div className="rounded-lg border p-3">
            <dt className="flex items-center gap-1 text-xs text-muted-foreground">
              <Users className="h-3.5 w-3.5" /> Para quantos
            </dt>
            <dd className="text-lg font-semibold">{data.contacts.pending} contatos</dd>
            {data.contacts.sent ? (
              <dd className="text-xs text-muted-foreground">{data.contacts.sent} já enviados</dd>
            ) : null}
          </div>
          <div className="rounded-lg border p-3">
            <dt className="flex items-center gap-1 text-xs text-muted-foreground">
              <Smartphone className="h-3.5 w-3.5" /> Por quais chips
            </dt>
            <dd className="text-lg font-semibold">
              {data.sendingChips} de {data.chips.length}
            </dd>
            <dd className="text-xs text-muted-foreground">cabem {data.remainingToday} hoje</dd>
          </div>
          <div className="rounded-lg border p-3">
            <dt className="flex items-center gap-1 text-xs text-muted-foreground">
              <Clock className="h-3.5 w-3.5" /> Ritmo
            </dt>
            <dd className="text-sm font-semibold">
              {describePace(data.paceSeconds, data.intervalSeconds, data.sendingChips)}
            </dd>
            <dd className="text-xs text-muted-foreground">
              janela {data.window.start}–{data.window.end} (Brasília)
            </dd>
          </div>
          <div className="rounded-lg border p-3">
            <dt className="flex items-center gap-1 text-xs text-muted-foreground">
              <CheckCircle2 className="h-3.5 w-3.5" /> Previsão de término
            </dt>
            <dd className="text-sm font-semibold">{formatFinish(finish)}</dd>
            <dd className="text-xs text-muted-foreground">
              pausa sozinha com {data.optOut.limit} opt-outs
            </dd>
          </div>
        </dl>

        <div className="space-y-2">
          <p className="text-xs font-medium text-muted-foreground">
            Chips do agente {data.agent.name ?? ""}
          </p>
          <ul className="space-y-2">
            {data.chips.map((chip) => (
              <ChipLine key={chip.deviceId} chip={chip} />
            ))}
            {data.chips.length === 0 ? (
              <li className="text-sm text-muted-foreground">Nenhum chip ligado ao agente.</li>
            ) : null}
          </ul>
        </div>

        {blocks.length || others.length ? (
          <ul className="space-y-2">
            {[...blocks, ...others.filter((check) => check.code !== "chip_offline")].map(
              (check, index) => (
                <CheckRow key={`${check.code}-${check.deviceId ?? index}`} check={check} />
              ),
            )}
          </ul>
        ) : null}

        <p className="text-xs text-muted-foreground">
          Opt-outs de WhatsApp na empresa: {data.optOut.total} (últimas 24 h: {data.optOut.last24h}
          ). Se esse número subir antes do clique, o disparo é barrado.
        </p>

        <div className="flex flex-wrap items-center gap-3">
          <Button
            size="lg"
            disabled={!ready || launch.isPending}
            onClick={() => {
              setReviewedOptouts(data.optOut.total);
              setConfirmOpen(true);
            }}
          >
            <Rocket className="mr-2 h-4 w-4" />
            {data.status === "paused" ? "Aprovar e continuar" : "Aprovar e disparar"}
          </Button>
          {!data.ownerCanLaunch ? (
            <span className="text-xs text-muted-foreground">
              Só o dono (Diretoria no EVA Flow) aprova e dispara.
            </span>
          ) : blocks.length ? (
            <span className="text-xs text-muted-foreground">
              Resolva os bloqueios acima para liberar.
            </span>
          ) : null}
        </div>
      </CardContent>

      <AlertDialog open={confirmOpen} onOpenChange={setConfirmOpen}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Disparar “{data.name}”?</AlertDialogTitle>
            <AlertDialogDescription>{launchSummary(data)}</AlertDialogDescription>
          </AlertDialogHeader>
          <div className="space-y-2">
            <Label htmlFor="launch-reason">Motivo (fica no histórico)</Label>
            <Textarea
              id="launch-reason"
              value={reason}
              maxLength={240}
              onChange={(event) => setReason(event.target.value)}
            />
            <p className="text-xs text-muted-foreground">
              Opt-outs conferidos agora: {reviewedOptouts}. Você pode pausar a qualquer momento.
            </p>
          </div>
          <AlertDialogFooter>
            <AlertDialogCancel disabled={launch.isPending}>Voltar</AlertDialogCancel>
            <AlertDialogAction
              disabled={launch.isPending || reason.trim().length < 4}
              onClick={(event) => {
                event.preventDefault();
                launch.mutate();
              }}
            >
              {launch.isPending ? "Disparando…" : "Disparar agora"}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </Card>
  );
}
