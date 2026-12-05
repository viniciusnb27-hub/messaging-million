import { useState } from "react";
import { Link } from "react-router-dom";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { AlertTriangle, CheckCircle2, Info, Rocket, ShieldAlert } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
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
import { GlassCard } from "@/components/eva";
import {
  campaignLaunchQueryKey,
  canLaunch,
  checkActionHref,
  fetchLaunchPreview,
  formatDuration,
  formatFinish,
  launchCampaign,
  previewFinish,
} from "@/lib/eva/campaign-launch-client";
import { fetchAudienceSummary } from "@/lib/eva/campaigns/campaign-actions-client";
import { formatCount, plainChecks, plainLaunchError } from "@/lib/eva/campaigns/campaign-home";
import { renderWhatsAppPreview } from "@/lib/eva/campaigns/campaign-wizard";
import { WhatsAppBubble } from "./WhatsAppBubble";

const levelIcon = { block: ShieldAlert, warning: AlertTriangle, info: Info } as const;
const levelClass = {
  block: "eva-tone-danger",
  warning: "eva-tone-warning",
  info: "eva-tone-info",
} as const;

/**
 * Revisar e iniciar: o que sai, para quantos, por quantos números, em que ritmo
 * e até quando. O banco confere tudo de novo no clique; se algo mudou, nada sai.
 */
export function CampaignLaunchReview({
  campaignId,
  campaignName,
  scheduled = false,
  onLaunched,
}: {
  campaignId: string;
  campaignName: string;
  scheduled?: boolean;
  onLaunched?: () => void;
}) {
  const queryClient = useQueryClient();
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [reviewedOptouts, setReviewedOptouts] = useState(0);

  const preview = useQuery({
    queryKey: campaignLaunchQueryKey(campaignId),
    queryFn: () => fetchLaunchPreview(campaignId),
    refetchInterval: 30_000,
  });
  const audience = useQuery({
    queryKey: ["eva", "campaign-audience", campaignId],
    queryFn: () => fetchAudienceSummary(campaignId),
  });

  const launch = useMutation({
    mutationFn: () =>
      launchCampaign({
        campaignId,
        expectedOptouts: reviewedOptouts,
        reason: "Iniciada pela Diretoria na tela Campanhas",
      }),
    onSuccess: () => {
      toast.success(scheduled ? "Campanha agendada." : "Campanha iniciada.");
      setConfirmOpen(false);
      onLaunched?.();
    },
    onError: (error) => {
      toast.error(plainLaunchError(error));
      setConfirmOpen(false);
    },
    onSettled: () => {
      void queryClient.invalidateQueries({ queryKey: campaignLaunchQueryKey(campaignId) });
      void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns"] });
    },
  });

  if (preview.isLoading) {
    return (
      <GlassCard className="p-5 text-sm text-muted-foreground" as="div">
        Conferindo a campanha…
      </GlassCard>
    );
  }
  if (preview.error || !preview.data) {
    return (
      <GlassCard className="p-5 text-sm" as="div">
        <p role="alert">Não foi possível conferir a campanha agora.</p>
        <Button variant="outline" size="sm" className="mt-3" onClick={() => void preview.refetch()}>
          Tentar de novo
        </Button>
      </GlassCard>
    );
  }

  const data = preview.data;
  const ready = canLaunch(data);
  const checks = plainChecks(data.checks);
  const sendingChips = data.chips.filter((chip) => chip.sends).length;
  const toSend = audience.data ? audience.data.ready : data.contacts.pending;
  const blocked = audience.data?.blocked ?? 0;
  const message = data.messages[0]
    ? renderWhatsAppPreview(data.messages[0], {
        agentName: data.agent.personaName,
        companyName: data.agent.companyName,
      })
    : null;
  const finish = formatFinish(previewFinish(data));
  const actionLabel = scheduled
    ? "Agendar campanha"
    : data.status === "paused"
      ? "Retomar campanha"
      : "Iniciar campanha";

  return (
    <div className="space-y-4">
      <dl className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <div className="rounded-2xl border border-border/60 p-3">
          <dt className="text-xs text-muted-foreground">Vai para</dt>
          <dd className="text-xl font-semibold" data-testid="review-ready">
            {formatCount(toSend)}
          </dd>
          <dd className="text-xs text-muted-foreground">contatos</dd>
        </div>
        <div className="rounded-2xl border border-border/60 p-3">
          <dt className="text-xs text-muted-foreground">Números enviando</dt>
          <dd className="text-xl font-semibold">{sendingChips}</dd>
          <dd className="text-xs text-muted-foreground">revezam sozinhos</dd>
        </div>
        <div className="rounded-2xl border border-border/60 p-3">
          <dt className="text-xs text-muted-foreground">Ritmo</dt>
          <dd className="text-sm font-semibold">
            1 mensagem a cada {formatDuration(data.paceSeconds)}
          </dd>
          <dd className="text-xs text-muted-foreground">
            das {data.window.start} às {data.window.end}
          </dd>
        </div>
        <div className="rounded-2xl border border-border/60 p-3">
          <dt className="text-xs text-muted-foreground">Termina</dt>
          <dd className="text-sm font-semibold">{finish}</dd>
        </div>
      </dl>

      {blocked > 0 ? (
        <p className="text-sm text-muted-foreground">
          {formatCount(blocked)} contato{blocked > 1 ? "s" : ""} da lista fica
          {blocked > 1 ? "m" : ""} de fora porque pediu{blocked > 1 ? "ram" : ""} para não receber
          mensagens.
        </p>
      ) : null}

      {message ? (
        <div className="space-y-1">
          <p className="text-xs font-medium text-muted-foreground">Como chega no WhatsApp</p>
          <WhatsAppBubble text={message} />
          {data.messages.length > 1 ? (
            <p className="text-xs text-muted-foreground">
              + {data.messages.length - 1} variação(ões), sorteadas por contato.
            </p>
          ) : null}
        </div>
      ) : null}

      {checks.length ? (
        <ul className="space-y-2" aria-label="Pontos a conferir">
          {checks.map((check) => {
            const Icon = levelIcon[check.level];
            const href =
              check.code === "delivery_unknown_pending"
                ? `/blasts/${campaignId}`
                : checkActionHref(check);
            return (
              <li
                key={check.code}
                className={`flex items-start gap-2 rounded-xl border px-3 py-2 text-sm ${levelClass[check.level]}`}
              >
                <Icon className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
                <span className="flex-1">
                  {check.text}
                  {check.count > 1 ? ` (${check.count})` : ""}
                </span>
                {href ? (
                  <Link to={href} className="shrink-0 text-xs font-medium underline">
                    Resolver
                  </Link>
                ) : null}
              </li>
            );
          })}
        </ul>
      ) : (
        <p className="flex items-center gap-2 text-sm text-success">
          <CheckCircle2 className="h-4 w-4" aria-hidden /> Tudo certo para iniciar.
        </p>
      )}

      <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
        <Button
          size="lg"
          className="w-full sm:w-auto"
          disabled={!ready || launch.isPending}
          onClick={() => {
            setReviewedOptouts(data.optOut.total);
            setConfirmOpen(true);
          }}
        >
          <Rocket className="mr-2 h-4 w-4" aria-hidden />
          {actionLabel}
        </Button>
        {!data.ownerCanLaunch ? (
          <span className="text-xs text-muted-foreground">Só o dono inicia campanhas.</span>
        ) : !ready ? (
          <span className="text-xs text-muted-foreground">
            Resolva os pontos acima para liberar.
          </span>
        ) : null}
      </div>

      <AlertDialog open={confirmOpen} onOpenChange={setConfirmOpen}>
        <AlertDialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <AlertDialogHeader>
            <AlertDialogTitle>
              {scheduled ? "Agendar" : data.status === "paused" ? "Retomar" : "Iniciar"} “
              {campaignName}”?
            </AlertDialogTitle>
            <AlertDialogDescription>
              {formatCount(toSend)} mensagens por {sendingChips} número(s), término previsto{" "}
              {finish}. Você pode pausar quando quiser.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter className="gap-2">
            <AlertDialogCancel disabled={launch.isPending}>Voltar</AlertDialogCancel>
            <AlertDialogAction
              disabled={launch.isPending}
              onClick={(event) => {
                event.preventDefault();
                launch.mutate();
              }}
            >
              {launch.isPending ? "Iniciando…" : scheduled ? "Agendar" : "Iniciar agora"}
            </AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}
