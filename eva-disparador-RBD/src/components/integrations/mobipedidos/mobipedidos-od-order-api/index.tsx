import { useState } from "react";
import { Copy, KeyRound, ShieldOff } from "lucide-react";
import { toast } from "sonner";
import { StatusBadge } from "@/components/eva";
import { ConfirmAction, EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import { useMobiPedidosStores } from "@/lib/eva/mobipedidos-backoffice";
import {
  describeOdError,
  useOdCreateCredential,
  useOdOrderApiOverview,
  useOdRevokeCredential,
  useOdSetEnabled,
  type OdCreatedCredential,
  type OdCredential,
  type OdOrderApiOverview,
} from "@/lib/eva/mobipedidos-od-order-api";

const ERROR_LABEL: Record<number, string> = {
  400: "pedido inválido",
  401: "credencial recusada",
  403: "acesso negado",
  404: "pedido não encontrado",
  422: "ação não permitida",
  429: "excesso de acessos",
  503: "serviço indisponível",
};

function errorLabel(status: number | null) {
  if (status === null) return "erro";
  return ERROR_LABEL[status] ?? (status >= 500 ? "falha do serviço" : "pedido recusado");
}

function formatWhen(value: string | null) {
  if (!value) return "nunca";
  return new Date(value).toLocaleString("pt-BR", {
    dateStyle: "short",
    timeStyle: "short",
    timeZone: "America/Sao_Paulo",
  });
}

function StorePicker({ onPick }: { onPick: (id: string) => void }) {
  const [search, setSearch] = useState("");
  const stores = useMobiPedidosStores({ search: search.trim() || null, limit: 8 });
  return (
    <section className="space-y-3" data-testid="od-store-picker">
      <div>
        <h3 className="text-sm font-semibold">Escolha a loja</h3>
        <p className="mt-1 text-xs text-muted-foreground">
          A Order API é ligada e as credenciais são geradas loja a loja.
        </p>
      </div>
      <Input
        value={search}
        onChange={(event) => setSearch(event.target.value)}
        placeholder="Buscar loja pelo nome"
        aria-label="Buscar loja"
        className="min-h-11"
      />
      {stores.isLoading ? <LoadingState rows={2} label="Carregando as lojas" /> : null}
      {stores.isError ? (
        <ErrorDataState
          compact
          title="Não foi possível carregar as lojas"
          onRetry={() => void stores.refetch()}
        />
      ) : null}
      <ul className="divide-y divide-border rounded-md border border-border">
        {(stores.data?.items ?? []).map((store) => (
          <li key={store.restaurant_id}>
            <button
              type="button"
              className="flex min-h-11 w-full items-center justify-between gap-3 px-3 py-2 text-left text-sm hover:bg-muted"
              onClick={() => onPick(store.restaurant_id)}
            >
              <span className="truncate font-medium">{store.name}</span>
              <span className="shrink-0 text-xs text-muted-foreground">{store.slug}</span>
            </button>
          </li>
        ))}
        {stores.data && stores.data.items.length === 0 ? (
          <li className="p-2">
            <EmptyDataState
              title="Nenhuma loja encontrada"
              description="Confira o nome digitado e tente de novo."
            />
          </li>
        ) : null}
      </ul>
    </section>
  );
}

function healthOf(credential: OdCredential) {
  if (credential.status === "revoked") return { tone: "neutral" as const, label: "Revogada" };
  if (credential.consecutive_failures >= 3)
    return { tone: "danger" as const, label: `${credential.consecutive_failures} falhas seguidas` };
  if (credential.consecutive_failures > 0)
    return { tone: "warning" as const, label: `${credential.consecutive_failures} falha(s)` };
  if (credential.last_success_at) return { tone: "success" as const, label: "Funcionando" };
  return { tone: "neutral" as const, label: "Sem acesso ainda" };
}

function SecretOnce({
  created,
  onDismiss,
}: {
  created: OdCreatedCredential;
  onDismiss: () => void;
}) {
  async function copy(value: string, what: string) {
    try {
      await navigator.clipboard.writeText(value);
      toast.success(`${what} copiado`);
    } catch {
      toast.error("Não foi possível copiar. Selecione e copie à mão.");
    }
  }
  return (
    <div
      className="space-y-3 rounded-md border border-warning bg-warning/10 p-4"
      role="alert"
      data-testid="od-secret-once"
    >
      <p className="text-sm font-semibold">Copie o segredo agora</p>
      <p className="text-xs text-muted-foreground">
        Este segredo aparece só desta vez. Depois, a Eva mostra apenas o final mascarado. Se perder,
        revogue e gere outra credencial.
      </p>
      {(
        [
          ["Client ID", created.client_id],
          ["Client secret", created.client_secret],
        ] as const
      ).map(([label, value]) => (
        <div key={label} className="flex items-center gap-2">
          <span className="w-28 shrink-0 text-xs text-muted-foreground">{label}</span>
          <code className="min-w-0 flex-1 truncate rounded bg-muted px-2 py-1 text-xs">
            {value}
          </code>
          <Button
            type="button"
            size="icon"
            variant="outline"
            aria-label={`Copiar ${label}`}
            className="min-h-11"
            onClick={() => void copy(value, label)}
          >
            <Copy className="size-4" aria-hidden="true" />
          </Button>
        </div>
      ))}
      <Button type="button" variant="secondary" size="sm" onClick={onDismiss} className="min-h-11">
        Já copiei, ocultar
      </Button>
    </div>
  );
}

function CredentialForm({
  overview,
  onCreated,
}: {
  overview: OdOrderApiOverview;
  onCreated: (created: OdCreatedCredential) => void;
}) {
  const create = useOdCreateCredential();
  const [partner, setPartner] = useState("");
  const [environment, setEnvironment] = useState<"sandbox" | "production">("sandbox");
  const [label, setLabel] = useState("");
  const [webhook, setWebhook] = useState("");

  function submit() {
    create.mutate(
      {
        restaurantId: overview.restaurant.id,
        partnerCode: partner,
        environment,
        label,
        webhookUrl: webhook,
      },
      {
        onSuccess: (created) => {
          onCreated(created);
          setLabel("");
          setWebhook("");
          toast.success("Credencial gerada");
        },
        onError: (error) => toast.error(describeOdError(error)),
      },
    );
  }

  return (
    <section className="space-y-3" data-testid="od-credential-form">
      <h3 className="text-sm font-semibold">Nova credencial de app parceiro</h3>
      <div className="grid gap-3 sm:grid-cols-2">
        <div className="space-y-1">
          <Label htmlFor="od-partner">App parceiro</Label>
          <Select value={partner} onValueChange={setPartner}>
            <SelectTrigger id="od-partner" className="min-h-11">
              <SelectValue placeholder="Escolha o app" />
            </SelectTrigger>
            <SelectContent>
              {overview.partners.map((p) => (
                <SelectItem key={p.code} value={p.code}>
                  {p.name}
                  {p.maturity === "in_development" ? " (em desenvolvimento)" : ""}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
        <div className="space-y-1">
          <Label htmlFor="od-env">Ambiente</Label>
          <Select
            value={environment}
            onValueChange={(value) => setEnvironment(value as "sandbox" | "production")}
          >
            <SelectTrigger id="od-env" className="min-h-11">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="sandbox">Teste (só pedidos de teste)</SelectItem>
              <SelectItem value="production">Produção (pedidos reais)</SelectItem>
            </SelectContent>
          </Select>
        </div>
        <div className="space-y-1">
          <Label htmlFor="od-label">Nome (opcional)</Label>
          <Input
            id="od-label"
            className="min-h-11"
            value={label}
            maxLength={80}
            onChange={(event) => setLabel(event.target.value)}
          />
        </div>
        <div className="space-y-1">
          <Label htmlFor="od-webhook">Endereço de aviso (opcional)</Label>
          <Input
            id="od-webhook"
            className="min-h-11"
            value={webhook}
            placeholder="https://..."
            onChange={(event) => setWebhook(event.target.value)}
          />
        </div>
      </div>
      <Button
        type="button"
        disabled={!partner || create.isPending}
        onClick={submit}
        className="min-h-11"
      >
        <KeyRound className="mr-2 size-4" aria-hidden="true" />
        {create.isPending ? "Gerando" : "Gerar credencial"}
      </Button>
    </section>
  );
}

function CredentialRow({
  credential,
  restaurantId,
}: {
  credential: OdCredential;
  restaurantId: string;
}) {
  const revoke = useOdRevokeCredential(restaurantId);
  const health = healthOf(credential);
  return (
    <li className="space-y-2 py-3" data-testid="od-credential-row">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="min-w-0">
          <p className="truncate text-sm font-medium">
            {credential.partner_name}
            {credential.label ? ` · ${credential.label}` : ""}
          </p>
          <p className="text-xs text-muted-foreground">
            {credential.environment === "sandbox" ? "Teste" : "Produção"} · criada em{" "}
            {formatWhen(credential.created_at)}
          </p>
        </div>
        <StatusBadge tone={health.tone}>{health.label}</StatusBadge>
      </div>
      <dl className="grid gap-x-4 gap-y-1 text-xs sm:grid-cols-2">
        <div className="flex gap-2">
          <dt className="text-muted-foreground">Client ID</dt>
          <dd className="truncate font-mono">{credential.client_id}</dd>
        </div>
        <div className="flex gap-2">
          <dt className="text-muted-foreground">Segredo</dt>
          <dd className="font-mono">{credential.secret_mask}</dd>
        </div>
        <div className="flex gap-2">
          <dt className="text-muted-foreground">Último acesso com sucesso</dt>
          <dd>{formatWhen(credential.last_success_at)}</dd>
        </div>
        <div className="flex gap-2">
          <dt className="text-muted-foreground">Último erro</dt>
          <dd>
            {credential.last_error_at
              ? `${formatWhen(credential.last_error_at)} (${errorLabel(credential.last_error_status)})`
              : "nenhum"}
          </dd>
        </div>
      </dl>
      {credential.status === "active" ? (
        <ConfirmAction
          destructive
          title="Revogar esta credencial?"
          description="O app parceiro perde o acesso na hora e não volta a usar este segredo. Para voltar, gere outra credencial."
          confirmLabel="Revogar credencial"
          onConfirm={() =>
            revoke.mutate(credential.id, {
              onSuccess: () => toast.success("Credencial revogada"),
              onError: (error) => toast.error(describeOdError(error)),
            })
          }
          trigger={
            <Button
              type="button"
              variant="outline"
              size="sm"
              disabled={revoke.isPending}
              className="min-h-11"
            >
              <ShieldOff className="mr-2 size-4" aria-hidden="true" />
              Revogar
            </Button>
          }
        />
      ) : null}
    </li>
  );
}

function StorePanel({ restaurantId, onBack }: { restaurantId: string; onBack: () => void }) {
  const overview = useOdOrderApiOverview(restaurantId);
  const setEnabled = useOdSetEnabled(restaurantId);
  const [created, setCreated] = useState<OdCreatedCredential | null>(null);

  if (overview.isLoading) return <LoadingState label="Carregando a Order API" />;
  if (overview.isError || !overview.data)
    return (
      <div className="space-y-2">
        <ErrorDataState
          title="Não foi possível carregar esta loja"
          message={describeOdError(overview.error)}
          onRetry={() => void overview.refetch()}
        />
        <Button type="button" variant="outline" size="sm" className="min-h-11" onClick={onBack}>
          Voltar
        </Button>
      </div>
    );
  const data = overview.data;

  return (
    <div className="space-y-6" data-testid="od-store-panel">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-base font-semibold">{data.restaurant.name}</h3>
        <Button type="button" variant="ghost" size="sm" onClick={onBack} className="min-h-11">
          Trocar de loja
        </Button>
      </div>

      <section className="flex flex-wrap items-center justify-between gap-3 rounded-md border border-border p-4">
        <div className="space-y-1">
          <p className="text-sm font-medium">Order API para PDVs nesta loja</p>
          <p className="text-xs text-muted-foreground">
            Com a chave desligada, nenhum app parceiro consegue token nem ler pedidos.
          </p>
          {!data.platform_enabled ? (
            <StatusBadge tone="neutral">Desligado na plataforma</StatusBadge>
          ) : null}
        </div>
        <div className="flex items-center gap-2">
          <StatusBadge tone={data.store_enabled ? "success" : "neutral"}>
            {data.store_enabled ? "Ligado" : "Desligado"}
          </StatusBadge>
          {data.store_enabled ? (
            <ConfirmAction
              destructive
              title="Desligar a Order API desta loja?"
              description="Os apps parceiros perdem o acesso na hora: não conseguem novo token, ler pedidos nem receber avisos. As credenciais continuam guardadas."
              confirmLabel="Desligar Order API"
              onConfirm={() =>
                setEnabled.mutate(false, {
                  onSuccess: () => toast.success("Order API desligada"),
                  onError: (error) => toast.error(describeOdError(error)),
                })
              }
              trigger={
                <Switch
                  aria-label="Desligar a Order API desta loja"
                  checked
                  disabled={setEnabled.isPending}
                />
              }
            />
          ) : (
            <Switch
              aria-label="Ligar a Order API desta loja"
              checked={false}
              disabled={setEnabled.isPending}
              onCheckedChange={() =>
                setEnabled.mutate(true, {
                  onSuccess: () => toast.success("Order API ligada"),
                  onError: (error) => toast.error(describeOdError(error)),
                })
              }
            />
          )}
        </div>
      </section>

      {created ? <SecretOnce created={created} onDismiss={() => setCreated(null)} /> : null}

      <CredentialForm overview={data} onCreated={setCreated} />

      <section className="space-y-2" data-testid="od-credential-list">
        <h3 className="text-sm font-semibold">Credenciais da loja</h3>
        {data.credentials.length === 0 ? (
          <EmptyDataState
            title="Nenhuma credencial ainda"
            description="Escolha o app parceiro acima e gere a primeira credencial desta loja."
          />
        ) : (
          <ul className="divide-y divide-border">
            {data.credentials.map((credential) => (
              <CredentialRow
                key={credential.id}
                credential={credential}
                restaurantId={restaurantId}
              />
            ))}
          </ul>
        )}
      </section>
    </div>
  );
}

/** Painel "Order API para PDVs": liga/desliga por loja e credenciais de app parceiro. */
export default function OpenDeliveryOrderApiPanel() {
  const [restaurantId, setRestaurantId] = useState<string | null>(null);
  return (
    <div className="space-y-6" data-testid="od-order-api-panel">
      <header className="space-y-1">
        <h2 className="text-base font-semibold">Order API para PDVs</h2>
        <p className="text-sm text-muted-foreground">
          PDVs e integradores (PDV Legal, OnPDV, Suitable e outros) leem e atualizam os pedidos da
          loja pelo padrão Open Delivery, com credencial própria por loja e por app.
        </p>
      </header>
      {restaurantId ? (
        <StorePanel restaurantId={restaurantId} onBack={() => setRestaurantId(null)} />
      ) : (
        <StorePicker onPick={setRestaurantId} />
      )}
    </div>
  );
}
