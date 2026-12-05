import { useState } from "react";
import { useMutation } from "@tanstack/react-query";
import { MessageCircleReply, RefreshCw } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
import { Button } from "@/components/ui/button";
import { toast } from "sonner";
import {
  activeReceptiveAgent,
  CAMPAIGN_SCOPE_DAYS,
  explainReplyScopeError,
  expiresInDays,
  RECEPTIVE_SCOPE_DAYS,
  receptiveCandidates,
  useWhatsAppReplyScopeAction,
  useWhatsAppReplyScopeOverview,
  type ReplyScopeCampaign,
  type ReplyScopeDevice,
} from "@/lib/eva/whatsapp-reply-scopes";
import { authorizeCampaignReplyAllChips } from "@/lib/eva/chip-pool-client";

const selectClass =
  "h-9 rounded-md border border-input bg-background px-2 text-sm text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring";

function formatDate(value: string | null | undefined) {
  if (!value) return "—";
  return new Date(value).toLocaleString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    day: "2-digit",
    month: "2-digit",
    year: "numeric",
    hour: "2-digit",
    minute: "2-digit",
  });
}

type Action = ReturnType<typeof useWhatsAppReplyScopeAction>;
type AllChipsAction = ReturnType<typeof useAllChipsReplyAction>;

/** Autoriza as respostas da campanha em todos os chips dela de uma vez (Diretoria). */
function useAllChipsReplyAction(empresaId: string | null | undefined, onDone: () => void) {
  return useMutation({
    mutationFn: (input: {
      campaignId: string;
      expiresAt: string;
      maxAttempts: number;
      reason: string;
    }) => {
      if (!empresaId) throw new Error("whatsapp_reply_scope_empresa_required");
      return authorizeCampaignReplyAllChips({ empresaId, ...input });
    },
    onSettled: onDone,
  });
}

function DeviceRow({ device, action }: { device: ReplyScopeDevice; action: Action }) {
  const candidates = receptiveCandidates(device);
  const current = activeReceptiveAgent(device);
  const [agentId, setAgentId] = useState(current?.agentId ?? candidates[0]?.agentId ?? "");
  const [days, setDays] = useState<number>(90);
  const scope = device.receptiveScope;
  const scopeLive = Boolean(scope && !scope.expired && scope.agentId === current?.agentId);

  const run = (input: Parameters<Action["mutate"]>[0], done: string) =>
    action.mutate(input, {
      onSuccess: () => toast.success(done),
      onError: (error) =>
        toast.error("Ação recusada", { description: explainReplyScopeError(error) }),
    });

  return (
    <li className="grid gap-3 py-4 first:pt-0 last:pb-0">
      <div className="flex flex-wrap items-center gap-2">
        <h3 className="font-semibold">{device.name}</h3>
        <StatusBadge tone={device.status === "connected" ? "success" : "warning"}>
          {device.status === "connected" ? "Conectado" : device.status}
        </StatusBadge>
        <span className="text-xs text-muted-foreground">
          Produto do chip: {device.productKey ?? "não definido"}
        </span>
      </div>
      <p className="text-sm text-muted-foreground">
        Atende quem chama:{" "}
        <strong className="text-foreground">{current ? current.name : "ninguém"}</strong>
        {scope ? (
          <>
            {" "}
            · resposta da IA autorizada até{" "}
            <strong className="text-foreground">{formatDate(scope.expiresAt)}</strong>
            {scope.expired ? " (vencido)" : ""}
          </>
        ) : (
          " · resposta da IA não autorizada"
        )}
      </p>
      <div className="flex flex-wrap items-center gap-2">
        <label className="sr-only" htmlFor={`agent-${device.deviceId}`}>
          Agente receptivo
        </label>
        <select
          id={`agent-${device.deviceId}`}
          className={selectClass}
          value={agentId}
          onChange={(event) => setAgentId(event.target.value)}
          disabled={candidates.length === 0}
        >
          {candidates.length === 0 ? (
            <option value="">Nenhum agente receptivo ativo do produto do chip</option>
          ) : null}
          {candidates.map((agent) => (
            <option key={agent.agentId} value={agent.agentId}>
              {agent.name} ({agent.lifecycle === "active" ? "atendendo" : agent.lifecycle})
            </option>
          ))}
        </select>
        <label className="sr-only" htmlFor={`days-${device.deviceId}`}>
          Prazo
        </label>
        <select
          id={`days-${device.deviceId}`}
          className={selectClass}
          value={days}
          onChange={(event) => setDays(Number(event.target.value))}
        >
          {RECEPTIVE_SCOPE_DAYS.map((value) => (
            <option key={value} value={value}>
              {value} dias
            </option>
          ))}
        </select>
        {scopeLive && scope ? (
          <Button
            size="sm"
            variant="outline"
            disabled={action.isPending}
            onClick={() =>
              run(
                {
                  kind: "scope_renew",
                  scopeId: scope.scopeId,
                  expiresAt: expiresInDays(days),
                  reason: `Dono renova o atendimento do chip ${device.name}`,
                },
                "Atendimento renovado",
              )
            }
          >
            <RefreshCw /> Renovar
          </Button>
        ) : (
          <Button
            size="sm"
            disabled={action.isPending || !agentId || device.status !== "connected"}
            onClick={() =>
              run(
                {
                  kind: "receptive_activate",
                  agentId,
                  deviceId: device.deviceId,
                  expiresAt: expiresInDays(days),
                  reason: `Dono liga o atendimento receptivo no chip ${device.name}`,
                },
                "Atendimento ligado neste chip",
              )
            }
          >
            <MessageCircleReply /> Ativar atendimento
          </Button>
        )}
      </div>
    </li>
  );
}

function CampaignRow({
  campaign,
  action,
  allChips,
}: {
  campaign: ReplyScopeCampaign;
  action: Action;
  allChips: AllChipsAction;
}) {
  const [days, setDays] = useState<number>(3);
  const canAllowlist = ["pending", "paused", "running"].includes(campaign.status);
  const canReply = ["pending", "running", "paused", "completed"].includes(campaign.status);

  const run = (input: Parameters<Action["mutate"]>[0], done: string) =>
    action.mutate(input, {
      onSuccess: (result) =>
        toast.success(done, {
          description:
            typeof result?.invalidDestinations === "number" && result.invalidDestinations > 0
              ? `${result.invalidDestinations} número(s) inválido(s) ficaram de fora.`
              : undefined,
        }),
      onError: (error) =>
        toast.error("Ação recusada", { description: explainReplyScopeError(error) }),
    });

  return (
    <li className="grid gap-2 py-4 first:pt-0 last:pb-0">
      <div className="flex flex-wrap items-center gap-2">
        <h3 className="font-semibold">{campaign.name}</h3>
        <StatusBadge tone="info">{campaign.status}</StatusBadge>
        <span className="text-xs text-muted-foreground">
          {campaign.agentName ?? "sem agente"} · {campaign.sentContacts}/{campaign.contacts}{" "}
          enviados
        </span>
      </div>
      <p className="text-sm text-muted-foreground">
        Números autorizados: {campaign.allowlist.valid}/{campaign.contacts}
        {campaign.allowlist.expiresAt ? ` até ${formatDate(campaign.allowlist.expiresAt)}` : ""}
        {" · "}
        IA responde:{" "}
        {campaign.replyScope
          ? `${campaign.replyScope.approvedContacts} contatos até ${formatDate(campaign.replyScope.expiresAt)} (${campaign.replyScope.usedAttempts}/${campaign.replyScope.maxAttempts} respostas)`
          : "não autorizado"}
      </p>
      <div className="flex flex-wrap items-center gap-2">
        <label className="sr-only" htmlFor={`cdays-${campaign.campaignId}`}>
          Prazo
        </label>
        <select
          id={`cdays-${campaign.campaignId}`}
          className={selectClass}
          value={days}
          onChange={(event) => setDays(Number(event.target.value))}
        >
          {CAMPAIGN_SCOPE_DAYS.map((value) => (
            <option key={value} value={value}>
              {value} {value === 1 ? "dia" : "dias"}
            </option>
          ))}
        </select>
        <Button
          size="sm"
          variant="outline"
          disabled={action.isPending || !canAllowlist}
          onClick={() =>
            run(
              {
                kind: "campaign_allowlist",
                campaignId: campaign.campaignId,
                expiresAt: expiresInDays(days),
                maxAttempts: 1,
                reason: `Dono autoriza os números da campanha ${campaign.name}`.slice(0, 240),
              },
              "Números da campanha autorizados",
            )
          }
        >
          Autorizar números
        </Button>
        <Button
          size="sm"
          variant="outline"
          disabled={action.isPending || !canReply || campaign.contacts === 0}
          onClick={() =>
            run(
              {
                kind: "campaign_reply",
                campaignId: campaign.campaignId,
                expiresAt: expiresInDays(days),
                maxAttempts: Math.min(1000, Math.max(10, campaign.contacts * 10)),
                reason: `Dono autoriza a IA a responder a campanha ${campaign.name}`.slice(0, 240),
              },
              "IA autorizada a responder os contatos da campanha",
            )
          }
        >
          Autorizar respostas
        </Button>
        <Button
          size="sm"
          variant="outline"
          disabled={allChips.isPending || action.isPending || !canReply || campaign.contacts === 0}
          onClick={() =>
            allChips.mutate(
              {
                campaignId: campaign.campaignId,
                expiresAt: expiresInDays(days),
                maxAttempts: Math.min(1000, Math.max(10, campaign.contacts * 10)),
                reason:
                  `Dono autoriza a IA a responder a campanha ${campaign.name} em todos os chips`.slice(
                    0,
                    240,
                  ),
              },
              {
                onSuccess: (result) =>
                  toast.success("IA autorizada em todos os chips da campanha", {
                    description:
                      result.skippedDevices.length > 0
                        ? `${result.scopes.length} chip(s) autorizados; ${result.skippedDevices.length} ficaram de fora.`
                        : `${result.scopes.length} chip(s) autorizados.`,
                  }),
                onError: (error) =>
                  toast.error("Ação recusada", {
                    description: error instanceof Error ? error.message : String(error),
                  }),
              },
            )
          }
        >
          Autorizar em todos os chips
        </Button>
      </div>
    </li>
  );
}

/** Atendimento pelo WhatsApp: quem responde em cada chip e o que está autorizado. */
export function WhatsAppReplyScopesPanel({ empresaId }: { empresaId: string | null | undefined }) {
  const overview = useWhatsAppReplyScopeOverview(empresaId);
  const action = useWhatsAppReplyScopeAction(empresaId);
  const allChips = useAllChipsReplyAction(empresaId, () => void overview.refetch());
  const data = overview.data;

  return (
    <section aria-labelledby="whatsapp-reply-title">
      <GlassCard className="space-y-5 p-6" as="div">
        <div className="flex flex-wrap items-start justify-between gap-3">
          <div>
            <h2 id="whatsapp-reply-title" className="text-xl font-semibold">
              Atendimento pelo WhatsApp
            </h2>
            <p className="mt-1 text-sm text-muted-foreground">
              Quem responde em cada chip, até quando a IA pode responder e quais números de campanha
              estão liberados. Cada ação fica registrada. Ligar o envio da campanha e as respostas
              no agendador continua sendo um passo separado do dono.
            </p>
          </div>
          <Button
            size="sm"
            variant="ghost"
            onClick={() => void overview.refetch()}
            disabled={overview.isFetching}
          >
            <RefreshCw className={overview.isFetching ? "animate-spin" : undefined} /> Atualizar
          </Button>
        </div>

        {overview.isLoading ? <p className="text-sm text-muted-foreground">Carregando…</p> : null}
        {overview.isError ? (
          <Alert variant="destructive">
            <AlertTitle>Leitura indisponível</AlertTitle>
            <AlertDescription>{explainReplyScopeError(overview.error)}</AlertDescription>
          </Alert>
        ) : null}

        {data ? (
          <>
            {data.alerts.length > 0 ? (
              <ul className="space-y-2" aria-label="Alertas do atendimento">
                {data.alerts.map((alert) => (
                  <li key={`${alert.code}:${alert.deviceId ?? alert.campaignId ?? ""}`}>
                    <Alert variant={alert.level === "critical" ? "destructive" : "default"}>
                      <AlertTitle>{alert.level === "critical" ? "Parado" : "Atenção"}</AlertTitle>
                      <AlertDescription>{alert.message}</AlertDescription>
                    </Alert>
                  </li>
                ))}
              </ul>
            ) : (
              <p className="text-sm text-muted-foreground">
                Nenhum alerta: os chips têm atendimento.
              </p>
            )}

            <div>
              <h3 className="mb-2 text-sm font-semibold uppercase text-muted-foreground">Chips</h3>
              {data.devices.length === 0 ? (
                <p className="text-sm text-muted-foreground">Nenhum chip ligado a esta empresa.</p>
              ) : (
                <ul className="divide-y divide-border/55">
                  {data.devices.map((device) => (
                    <DeviceRow key={device.deviceId} device={device} action={action} />
                  ))}
                </ul>
              )}
            </div>

            <div>
              <h3 className="mb-2 text-sm font-semibold uppercase text-muted-foreground">
                Campanhas dos últimos 60 dias
              </h3>
              {data.campaigns.length === 0 ? (
                <p className="text-sm text-muted-foreground">Nenhuma campanha de WhatsApp.</p>
              ) : (
                <ul className="divide-y divide-border/55">
                  {data.campaigns.map((campaign) => (
                    <CampaignRow
                      key={campaign.campaignId}
                      campaign={campaign}
                      action={action}
                      allChips={allChips}
                    />
                  ))}
                </ul>
              )}
            </div>
          </>
        ) : null}
      </GlassCard>
    </section>
  );
}
