import { useState, type FormEvent } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Button } from "@/components/ui/button";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  approveMobiPedidosChannelConnection,
  mobiPedidosActionMessage,
  useMobiPedidosChannelConnections,
  useMobiPedidosStoreChannels,
  type MobiPedidosChannelConnection,
  type MobiPedidosStoreChannels,
} from "@/lib/eva/mobipedidos-backoffice";
import { NO_DATA, formatDateTime, type Tone } from "./StoreFormat";

const GATEWAY: Record<string, string> = { asaas: "Asaas", paglog: "Paglog" };
const ENVIRONMENT: Record<string, string> = { sandbox: "Teste", production: "Produção" };
const ACCOUNT: Record<string, string> = {
  draft: "Rascunho",
  active: "Ativa",
  suspended: "Suspensa",
  closed: "Encerrada",
};
const CHARGE: Record<string, string> = {
  creating: "Criando",
  pending: "Aguardando",
  paid: "Pagas",
  late_paid: "Pagas fora do prazo",
  expired: "Expiradas",
  cancelled: "Canceladas",
  review: "Em revisão",
  refund_pending: "Estorno pendente",
  refunded: "Estornadas",
};
const DISPATCH: Record<string, string> = {
  requested: "Pedidas",
  sending: "Enviando",
  pending: "Aguardando motoboy",
  accepted: "Aceitas",
  in_progress: "Em rota",
  rejected: "Recusadas",
  request_failed: "Falharam",
  cancel_requested: "Cancelamento pedido",
  cancelled: "Canceladas",
  returned: "Devolvidas",
  finished: "Entregues",
};

const CHANNEL: Record<string, string> = { ifood: "iFood", "99food": "99Food" };
const CONNECTION: Record<string, { label: string; tone: Tone }> = {
  pending_approval: { label: "Aguardando aprovação", tone: "warning" },
  sandbox: { label: "Aprovada para teste", tone: "info" },
  active: { label: "Ativa", tone: "success" },
  disabled: { label: "Desligada", tone: "neutral" },
  error: { label: "Com erro", tone: "danger" },
};

function Row({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="flex flex-wrap items-center justify-between gap-2 text-sm">
      <dt className="text-muted-foreground">{label}</dt>
      <dd className="font-medium">{children}</dd>
    </div>
  );
}

function YesNo({ value, no = "Não" }: { value: boolean; no?: string }) {
  const tone: Tone = value ? "success" : "neutral";
  return <StatusBadge tone={tone}>{value ? "Sim" : no}</StatusBadge>;
}

function counts(map: Record<string, number>, labels: Record<string, string>) {
  const entries = Object.entries(map).filter(([, qty]) => qty > 0);
  if (entries.length === 0) return "nenhuma nos últimos 30 dias";
  return entries.map(([key, qty]) => `${labels[key] ?? key}: ${qty}`).join(" · ");
}

function Payment({ data }: { data: MobiPedidosStoreChannels["payment"] }) {
  return (
    <GlassCard as="article" className="space-y-3 p-4 sm:p-5">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-base font-semibold">Pix do consumidor</h2>
        <StatusBadge tone={data.ready ? "success" : "neutral"}>
          {data.ready ? "Pronto para cobrar" : "Não cobra ainda"}
        </StatusBadge>
      </div>
      <dl className="space-y-2">
        <Row label="Recurso ligado na EVA">
          <YesNo value={data.flag_enabled} no="Desligado" />
        </Row>
        <Row label="Gateway escolhido">{data.gateway ? GATEWAY[data.gateway] : NO_DATA}</Row>
        <Row label="Ambiente">{data.environment ? ENVIRONMENT[data.environment] : NO_DATA}</Row>
        <Row label="Pix ativo na loja">
          <YesNo value={data.pix_enabled} />
        </Row>
        <Row label="Conta do gateway">
          {data.account_status ? ACCOUNT[data.account_status] : "sem conta"}
        </Row>
        <Row label="Chave cadastrada">
          <YesNo value={data.api_key_set} />
        </Row>
        <Row label="Token do webhook">
          <YesNo value={data.webhook_token_set} />
        </Row>
        <Row label="Cobranças (30 dias)">{counts(data.charges_30d, CHARGE)}</Row>
        <Row label="Estornos com falha">{data.refunds_failed}</Row>
      </dl>
    </GlassCard>
  );
}

function Freemobi({ data }: { data: MobiPedidosStoreChannels["freemobi"] }) {
  return (
    <GlassCard as="article" className="space-y-3 p-4 sm:p-5">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-base font-semibold">Entrega Freemobi</h2>
        <StatusBadge tone={data.enabled && data.flag_enabled ? "success" : "neutral"}>
          {data.enabled && data.flag_enabled ? "Ligada" : "Desligada"}
        </StatusBadge>
      </div>
      <dl className="space-y-2">
        <Row label="Recurso ligado na EVA">
          <YesNo value={data.flag_enabled} no="Desligado" />
        </Row>
        <Row label="Loja configurada">
          <YesNo value={data.configured} />
        </Row>
        <Row label="Chamada do motoboy">
          {data.dispatch_mode === "auto"
            ? "Automática"
            : data.dispatch_mode === "manual"
              ? "Manual"
              : NO_DATA}
        </Row>
        <Row label="Sem cotação">
          {data.fallback_mode === "pickup_only"
            ? "Só retirada"
            : data.fallback_mode === "zone"
              ? "Taxa da zona"
              : NO_DATA}
        </Row>
        <Row label="Endereço de coleta">
          <YesNo value={data.pickup_address_set} no="Falta" />
        </Row>
        <Row label="Credenciais">
          <YesNo value={data.credentials_set} no="Faltam" />
        </Row>
        <Row label="Cotações (30 dias)">{data.quotes_30d}</Row>
        <Row label="Entregas (30 dias)">{counts(data.dispatches_30d, DISPATCH)}</Row>
        <Row label="Pedem ação do lojista">{data.needs_merchant_action}</Row>
        <Row label="Última chamada">{formatDateTime(data.last_dispatch_at)}</Row>
        <Row label="Último código de erro">{data.last_error_code ?? "nenhum"}</Row>
      </dl>
    </GlassCard>
  );
}

function ApproveDialog({
  connection,
  restaurantId,
  onClose,
}: {
  connection: MobiPedidosChannelConnection;
  restaurantId: string;
  onClose: () => void;
}) {
  const queryClient = useQueryClient();
  const [evidence, setEvidence] = useState("");
  const channel = CHANNEL[connection.channel_code] ?? connection.channel_code;
  const size = evidence.trim().length;
  const mutation = useMutation({
    mutationFn: () =>
      approveMobiPedidosChannelConnection({
        connectionId: connection.id,
        evidence: evidence.trim(),
        externalMerchantId: connection.external_merchant_id,
      }),
    onSuccess: async () => {
      toast.success(`Conexão com ${channel} aprovada para teste.`);
      onClose();
    },
    // Também depois de recusa: o merchant pode ter mudado e a tela não deve seguir com o dado antigo.
    onSettled: async () => {
      await queryClient.invalidateQueries({
        queryKey: ["mobipedidos-backoffice", "channel-connections", restaurantId],
      });
    },
  });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    mutation.mutate();
  };

  return (
    <AlertDialog open onOpenChange={(open) => !open && onClose()}>
      <AlertDialogContent>
        <form onSubmit={submit} className="space-y-4">
          <AlertDialogHeader>
            <AlertDialogTitle>Aprovar conexão com {channel}?</AlertDialogTitle>
            <AlertDialogDescription>
              O merchant {connection.external_merchant_id ?? NO_DATA} passa a receber pedidos de
              teste nesta loja. Ir para produção segue manual, na homologação.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <div className="space-y-1">
            <Label htmlFor="channel-evidence">
              Evidência de posse do merchant (fica registrada)
            </Label>
            <Textarea
              id="channel-evidence"
              value={evidence}
              maxLength={200}
              onChange={(event) => setEvidence(event.target.value)}
            />
          </div>
          {mutation.isError ? (
            <p role="alert" className="text-sm text-destructive">
              {mobiPedidosActionMessage(mutation.error)}
            </p>
          ) : null}
          <AlertDialogFooter>
            <AlertDialogCancel type="button">Voltar</AlertDialogCancel>
            <Button type="submit" disabled={size < 5 || size > 200 || mutation.isPending}>
              Confirmar aprovação
            </Button>
          </AlertDialogFooter>
        </form>
      </AlertDialogContent>
    </AlertDialog>
  );
}

function ChannelConnections({ restaurantId }: { restaurantId: string }) {
  const query = useMobiPedidosChannelConnections(restaurantId);
  const [target, setTarget] = useState<MobiPedidosChannelConnection | null>(null);
  if (query.isLoading) return null;
  return (
    <GlassCard as="article" className="space-y-3 p-4 sm:p-5 lg:col-span-2">
      <h2 className="text-base font-semibold">Canais externos</h2>
      {query.isError || !query.data ? (
        <p className="text-sm text-muted-foreground">
          Não foi possível ler as conexões desta loja.
        </p>
      ) : query.data.items.length === 0 ? (
        <p className="text-sm text-muted-foreground">Nenhuma conexão pedida pelo lojista.</p>
      ) : (
        <ul className="space-y-2">
          {query.data.items.map((connection) => {
            const state = CONNECTION[connection.status];
            const channel = CHANNEL[connection.channel_code] ?? connection.channel_code;
            return (
              <li key={connection.id} className="flex flex-wrap items-center gap-2 text-sm">
                <span className="font-medium">{channel}</span>
                <span className="break-all text-muted-foreground">
                  {connection.external_merchant_id ?? NO_DATA}
                </span>
                <StatusBadge tone={state?.tone ?? "neutral"}>
                  {state?.label ?? connection.status}
                </StatusBadge>
                {connection.status === "pending_approval" ? (
                  <Button
                    size="sm"
                    className="ml-auto"
                    aria-label={`Aprovar conexão com ${channel}`}
                    onClick={() => setTarget(connection)}
                  >
                    Aprovar
                  </Button>
                ) : null}
              </li>
            );
          })}
        </ul>
      )}
      {target ? (
        <ApproveDialog
          key={target.id}
          connection={target}
          restaurantId={restaurantId}
          onClose={() => setTarget(null)}
        />
      ) : null}
    </GlassCard>
  );
}

/** Gateway, Freemobi e canais da loja. A gravação do gateway fica no cartão do Pix. */
export function StoreChannelsCard({ restaurantId }: { restaurantId: string }) {
  const query = useMobiPedidosStoreChannels(restaurantId);
  if (query.isLoading) {
    return (
      <GlassCard className="p-4 text-sm text-muted-foreground">
        Carregando pagamento e entrega…
      </GlassCard>
    );
  }
  if (query.isError || !query.data) {
    return (
      <GlassCard className="p-4 text-sm text-muted-foreground">
        Não foi possível carregar pagamento e entrega desta loja.
      </GlassCard>
    );
  }
  return (
    <div className="grid gap-4 lg:grid-cols-2">
      <Payment data={query.data.payment} />
      <Freemobi data={query.data.freemobi} />
      <ChannelConnections restaurantId={restaurantId} />
    </div>
  );
}
