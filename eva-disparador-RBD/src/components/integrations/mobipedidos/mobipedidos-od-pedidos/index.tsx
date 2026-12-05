import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import {
  IntegrationStateBar,
  type IntegrationState,
} from "@/components/eva/integrations/IntegrationStateBar";
import {
  useOdFlag,
  useOdOverview,
  useSetOdFlag,
  type OdPartnerRow,
} from "@/lib/eva/mobipedidos-od-pedidos";

const NO_DATA = "—";
const AUTH: Record<OdPartnerRow["auth_mode"], string> = {
  client_credentials: "Credencial por loja",
  app_token: "Credencial única do app",
  shop_token: "Token fixo por loja",
};
const EVENTS: Record<OdPartnerRow["events_mode"], string> = {
  polling: "Consulta periódica",
  webhook: "Webhook",
  both: "Consulta e webhook",
};

/** Código técnico do erro vira frase em português; o código cru não aparece na tela. */
function errorLabel(code: string | null): string {
  if (!code) return "Falha na integração";
  if (/-401-/.test(code)) return "Credencial recusada pelo parceiro";
  if (/-503-|-502-/.test(code)) return "Parceiro indisponível";
  if (/-422-/.test(code)) return "Pedido recusado";
  if (/-400-/.test(code)) return "Dados inválidos do parceiro";
  return "Falha na integração";
}

function isPermissionError(error: unknown): boolean {
  const message = error instanceof Error ? error.message : "";
  return /MP-BACKOFFICE-403|42501|permission denied/i.test(message);
}

function formatDateTime(value: string | null | undefined) {
  if (!value) return NO_DATA;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return NO_DATA;
  return new Intl.DateTimeFormat("pt-BR", {
    dateStyle: "short",
    timeStyle: "short",
    timeZone: "America/Sao_Paulo",
  }).format(date);
}

function credentialLabel(partner: OdPartnerRow) {
  const { credentials } = partner;
  const stored =
    partner.auth_mode === "shop_token"
      ? credentials.access_token
      : credentials.client_id && credentials.client_secret;
  return stored ? `Gravada ${credentials.mask}` : "Não gravada";
}

function partnerState(partner: OdPartnerRow): {
  tone: "success" | "danger" | "neutral";
  label: string;
} {
  if (partner.max_consecutive_failures >= 3) return { tone: "danger", label: "Com falhas" };
  if (partner.enabled) return { tone: "success", label: "Ligado" };
  if (!partner.configured) return { tone: "neutral", label: "Aguardando dados do parceiro" };
  return { tone: "neutral", label: "Desligado" };
}

type OdOverview = ReturnType<typeof useOdOverview>["data"];

/** Junta empresa, motor e parceiros em UM estado para o dono. */
export function odPedidosStatus(
  flagOn: boolean | null,
  read: "loading" | "error" | "ok",
  overview: OdOverview,
): { state: IntegrationState; detail: string | null; lastActivity: string | null } {
  const none = { detail: null, lastActivity: null };
  if (flagOn === false)
    return {
      state: "off",
      detail: "Ligue para receber pedidos dos apps de pedido nesta empresa.",
      lastActivity: null,
    };
  if (flagOn === null || read === "loading") return { state: "needs_setup", ...none };
  if (read === "error" || !overview)
    return {
      state: "needs_setup",
      detail: "Não consegui ler os parceiros agora. Tente de novo.",
      lastActivity: null,
    };
  const partners = overview.partners ?? [];
  if (partners.some((p) => p.max_consecutive_failures >= 3))
    return {
      state: "error",
      detail: "Um parceiro está com falhas seguidas. Veja os cartões abaixo.",
      lastActivity: null,
    };
  if (!overview.od_enabled)
    return {
      state: "needs_setup",
      detail: "A empresa está ligada, mas o motor de pedidos está desligado.",
      lastActivity: null,
    };
  if (!partners.some((p) => p.enabled && p.configured))
    return {
      state: "needs_setup",
      detail: "Falta ligar e configurar ao menos um parceiro (credencial e lojas).",
      lastActivity: null,
    };
  const times = partners
    .map((p) => (p.last_order_at ? new Date(p.last_order_at).getTime() : Number.NaN))
    .filter((t) => !Number.isNaN(t));
  return {
    state: "working",
    detail: null,
    lastActivity:
      times.length > 0
        ? formatDateTime(new Date(Math.max(...times)).toISOString())
        : "nenhum pedido ainda",
  };
}

export default function OpenDeliveryPedidosPanel({ empresaId }: { empresaId: string }) {
  const overview = useOdOverview();
  const flag = useOdFlag(empresaId);
  const setFlag = useSetOdFlag(empresaId);

  async function toggle(next: boolean) {
    try {
      await setFlag.mutateAsync(next);
      toast.success(next ? "Integração ligada para esta empresa." : "Integração desligada.");
    } catch {
      toast.error("Não foi possível mudar a integração. Tente de novo.");
    }
  }

  const switchDisabled = flag.isLoading || flag.isError || setFlag.isPending;
  const flagReady = !flag.isLoading && !flag.isError;
  const status = odPedidosStatus(
    flagReady ? flag.data === true : null,
    overview.isError ? "error" : overview.isLoading ? "loading" : "ok",
    overview.data,
  );
  const partnerNames = new Map(
    (overview.data?.partners ?? []).map((partner) => [partner.channel_code, partner.display_name]),
  );

  return (
    <div className="space-y-4" data-testid="od-pedidos-panel">
      <IntegrationStateBar
        title="Pedidos Open Delivery"
        description="Recebe pedidos de apps de pedido no padrão Open Delivery. Nada é enviado ou recebido enquanto estiver desligada."
        state={status.state}
        detail={status.detail}
        lastActivity={status.lastActivity}
        enabled={flagReady ? flag.data === true : null}
        switchBusy={switchDisabled}
        onToggle={(next) => void toggle(next)}
        switchName="Pedidos Open Delivery nesta empresa"
        turnOffTitle="Desligar Pedidos Open Delivery?"
        turnOffDescription="A empresa deixa de receber pedidos dos apps de pedido por esta integração. Pedidos já recebidos continuam na loja."
      />

      {overview.isLoading ? (
        <LoadingState rows={2} label="Carregando parceiros" />
      ) : overview.isError ? (
        isPermissionError(overview.error) ? (
          <EmptyDataState
            title="Sem acesso"
            description="Seu perfil não tem permissão para ver os parceiros desta integração."
          />
        ) : (
          <ErrorDataState compact onRetry={() => void overview.refetch()} />
        )
      ) : (
        <>
          <div className="flex items-center gap-2 text-xs text-muted-foreground">
            <StatusBadge tone={overview.data?.od_enabled ? "success" : "neutral"}>
              {overview.data?.od_enabled ? "Motor ligado" : "Motor desligado"}
            </StatusBadge>
            <span>Atualizado em {formatDateTime(overview.data?.generated_at)}</span>
          </div>
          {overview.data && overview.data.partners.length === 0 ? (
            <EmptyDataState
              title="Nenhum parceiro cadastrado"
              description="Quando houver apps de pedido configurados, eles aparecem aqui."
            />
          ) : (
            <div className="grid gap-3 md:grid-cols-2" data-testid="od-pedidos-partners">
              {overview.data?.partners.map((partner) => {
                const state = partnerState(partner);
                return (
                  <GlassCard key={partner.channel_code} className="space-y-2 p-4">
                    <div className="flex items-center justify-between gap-2">
                      <h3 className="text-sm font-semibold">{partner.display_name}</h3>
                      <StatusBadge tone={state.tone}>{state.label}</StatusBadge>
                    </div>
                    <dl className="grid grid-cols-2 gap-x-3 gap-y-1 text-xs">
                      <dt className="text-muted-foreground">Acesso</dt>
                      <dd>{AUTH[partner.auth_mode]}</dd>
                      <dt className="text-muted-foreground">Eventos</dt>
                      <dd>{EVENTS[partner.events_mode]}</dd>
                      <dt className="text-muted-foreground">Credencial</dt>
                      <dd>{credentialLabel(partner)}</dd>
                      <dt className="text-muted-foreground">Lojas</dt>
                      <dd>
                        {partner.connections.active} ativas, {partner.connections.sandbox} em teste,{" "}
                        {partner.connections.pending_approval} aguardando
                      </dd>
                      <dt className="text-muted-foreground">Último pedido</dt>
                      <dd>{formatDateTime(partner.last_order_at)}</dd>
                      <dt className="text-muted-foreground">Último erro</dt>
                      <dd>{formatDateTime(partner.last_error_at)}</dd>
                    </dl>
                  </GlassCard>
                );
              })}
            </div>
          )}
          {overview.data && overview.data.stores.length > 0 ? (
            <GlassCard className="space-y-2 p-4" data-testid="od-pedidos-stores">
              <h3 className="text-sm font-semibold">Lojas com sinais</h3>
              <ul className="divide-y divide-border/60 text-xs">
                {overview.data.stores.slice(0, 20).map((row) => (
                  <li
                    key={`${row.restaurant_id}:${row.channel_code}`}
                    className="flex flex-wrap items-center justify-between gap-2 py-2"
                  >
                    <span>
                      {row.store_name} · {partnerNames.get(row.channel_code) ?? "Parceiro"}
                    </span>
                    <span className="text-muted-foreground">
                      Pedido {formatDateTime(row.last_order_at)}
                      {row.consecutive_failures > 0
                        ? ` · ${row.consecutive_failures} falhas seguidas (${errorLabel(row.last_error_code)})`
                        : ""}
                    </span>
                  </li>
                ))}
              </ul>
            </GlassCard>
          ) : null}
        </>
      )}
    </div>
  );
}
