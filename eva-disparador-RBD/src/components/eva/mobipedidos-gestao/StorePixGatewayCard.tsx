import { useEffect, useState, type FormEvent } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  PIX_ACCOUNT_STATUS_LABEL,
  isPixOwnerRefusal,
  pixConfigKey,
  pixMessage,
  savePixAccount,
  savePixSecret,
  savePixSettings,
  setPixAccountStatus,
  usePixStoreConfig,
  type PixEnvironment,
  type PixGateway,
  type PixStoreAccount,
} from "@/lib/eva/mobipedidos-payments";
import { formatDateTime } from "./StoreFormat";

const selectClass =
  "min-h-11 w-full rounded-md border border-input bg-background px-3 text-sm text-foreground";

function SecretForm({
  account,
  reason,
  onSave,
  pending,
}: {
  account: PixStoreAccount;
  reason: string;
  onSave: (kind: "api_key" | "webhook_token", value: string) => void;
  pending: boolean;
}) {
  const [apiKey, setApiKey] = useState("");
  const [token, setToken] = useState("");
  const submit = (kind: "api_key" | "webhook_token", value: string, clear: () => void) => {
    onSave(kind, value);
    clear();
  };
  return (
    <div className="grid gap-3 sm:grid-cols-2">
      <div className="grid gap-2">
        <Label htmlFor={`pix-key-${account.id}`}>
          Chave da API{" "}
          {account.apiKeySetAt
            ? `(salva em ${formatDateTime(account.apiKeySetAt)}, final ${account.apiKeyLast4})`
            : "(não salva)"}
        </Label>
        <Input
          id={`pix-key-${account.id}`}
          type="password"
          autoComplete="off"
          value={apiKey}
          onChange={(event) => setApiKey(event.target.value)}
        />
        <Button
          type="button"
          variant="outline"
          className="min-h-11"
          disabled={pending || !apiKey || !reason.trim()}
          onClick={() => submit("api_key", apiKey, () => setApiKey(""))}
        >
          Salvar chave
        </Button>
      </div>
      <div className="grid gap-2">
        <Label htmlFor={`pix-token-${account.id}`}>
          Token do webhook{" "}
          {account.webhookTokenSetAt
            ? `(salvo em ${formatDateTime(account.webhookTokenSetAt)})`
            : "(não salvo)"}
        </Label>
        <Input
          id={`pix-token-${account.id}`}
          type="password"
          autoComplete="off"
          value={token}
          onChange={(event) => setToken(event.target.value)}
        />
        <Button
          type="button"
          variant="outline"
          className="min-h-11"
          disabled={pending || !token || !reason.trim()}
          onClick={() => submit("webhook_token", token, () => setToken(""))}
        >
          Salvar token
        </Button>
      </div>
    </div>
  );
}

/** Só para a Diretoria: para quem não é dono o banco recusa e o cartão não aparece. */
export function StorePixGatewayCard({ restaurantId }: { restaurantId: string }) {
  const query = usePixStoreConfig(restaurantId);
  const queryClient = useQueryClient();
  const [gateway, setGateway] = useState<PixGateway | "">("");
  const [environment, setEnvironment] = useState<PixEnvironment>("sandbox");
  const [pixEnabled, setPixEnabled] = useState(false);
  const [ttl, setTtl] = useState(15);
  const [reason, setReason] = useState("");
  const [accountRef, setAccountRef] = useState("");
  const [legalDocument, setLegalDocument] = useState("");
  const [legalName, setLegalName] = useState("");
  const [message, setMessage] = useState<string | null>(null);

  const settings = query.data?.settings;
  useEffect(() => {
    if (!settings) return;
    setGateway(settings.gateway ?? "");
    setEnvironment(settings.environment);
    setPixEnabled(settings.pixEnabled);
    setTtl(settings.pixTtlMinutes);
  }, [settings]);

  const mutation = useMutation({
    mutationFn: (work: () => Promise<unknown>) => work(),
    onSuccess: async () => {
      setMessage("Salvo.");
      await queryClient.invalidateQueries({ queryKey: pixConfigKey(restaurantId) });
    },
    onError: (error) => setMessage(pixMessage(error)),
  });

  if (query.isLoading) return null;
  if (query.isError && isPixOwnerRefusal(query.error)) return null;
  if (query.isError || !query.data) {
    return (
      <GlassCard as="article" className="p-4 sm:p-5">
        <p className="text-sm text-muted-foreground">
          Não foi possível ler o gateway desta loja. Tente recarregar a página.
        </p>
      </GlassCard>
    );
  }

  const config = query.data;
  const chosen = config.accounts.filter(
    (account) => account.gateway === gateway && account.environment === environment,
  );
  const saveSettings = (event: FormEvent) => {
    event.preventDefault();
    mutation.mutate(() =>
      savePixSettings(
        restaurantId,
        { gateway: gateway || null, environment, pixEnabled, pixTtlMinutes: ttl },
        reason,
      ),
    );
  };
  const saveAccount = (event: FormEvent) => {
    event.preventDefault();
    if (!gateway) return;
    mutation.mutate(() =>
      savePixAccount(
        restaurantId,
        { gateway, environment, accountRef, legalDocument, legalName },
        reason,
      ),
    );
  };

  return (
    <GlassCard as="article" className="space-y-4 p-4 sm:p-5">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="text-base font-semibold text-foreground">Pix do consumidor</h2>
        <StatusBadge tone={config.ready ? "success" : "neutral"}>
          {config.ready ? "Pronto para vender" : "Desligado"}
        </StatusBadge>
      </div>
      <p className="text-sm text-muted-foreground">
        O dinheiro cai na conta do gateway no CNPJ da loja. A Yatta não recebe nem repassa.
        {config.flagEnabled ? "" : " A chave geral do Pix está desligada para todas as lojas."}
      </p>

      <div className="grid gap-2">
        <Label htmlFor="pix-reason">Motivo (fica registrado)</Label>
        <Input
          id="pix-reason"
          maxLength={300}
          value={reason}
          onChange={(event) => setReason(event.target.value)}
        />
      </div>

      <form className="grid gap-3 sm:grid-cols-2" onSubmit={saveSettings}>
        <div className="grid gap-2">
          <Label htmlFor="pix-gateway">Gateway desta loja</Label>
          <select
            id="pix-gateway"
            className={selectClass}
            value={gateway}
            onChange={(event) => setGateway(event.target.value as PixGateway | "")}
          >
            <option value="">Nenhum</option>
            <option value="asaas">Asaas</option>
            <option value="paglog">Paglog</option>
          </select>
          {gateway === "paglog" &&
          !config.providers.some((item) => item.code === "paglog" && item.enabled) ? (
            <p className="text-xs text-muted-foreground">
              Paglog ainda não está liberada: a loja não vende por ela até o sandbox chegar.
            </p>
          ) : null}
        </div>
        <div className="grid gap-2">
          <Label htmlFor="pix-environment">Ambiente</Label>
          <select
            id="pix-environment"
            className={selectClass}
            value={environment}
            onChange={(event) => setEnvironment(event.target.value as PixEnvironment)}
          >
            <option value="sandbox">Sandbox (teste)</option>
            <option value="production">Produção</option>
          </select>
        </div>
        <div className="grid gap-2">
          <Label htmlFor="pix-ttl">Minutos para pagar</Label>
          <Input
            id="pix-ttl"
            type="number"
            min={5}
            max={60}
            value={ttl}
            onChange={(event) => setTtl(Number(event.target.value))}
          />
        </div>
        <label className="flex min-h-11 items-center gap-2 self-end text-sm text-foreground">
          <input
            type="checkbox"
            checked={pixEnabled}
            onChange={(event) => setPixEnabled(event.target.checked)}
          />
          Oferecer Pix nesta loja
        </label>
        <Button
          type="submit"
          className="min-h-11 sm:col-span-2"
          disabled={mutation.isPending || !reason.trim()}
        >
          Salvar escolha
        </Button>
      </form>

      {gateway && chosen.length === 0 ? (
        <form className="grid gap-3 sm:grid-cols-2" onSubmit={saveAccount}>
          <h3 className="text-sm font-semibold text-foreground sm:col-span-2">
            Conta da loja no gateway
          </h3>
          <div className="grid gap-2">
            <Label htmlFor="pix-account-ref">Referência da conta</Label>
            <Input
              id="pix-account-ref"
              value={accountRef}
              onChange={(event) => setAccountRef(event.target.value)}
            />
          </div>
          <div className="grid gap-2">
            <Label htmlFor="pix-document">CNPJ da loja</Label>
            <Input
              id="pix-document"
              inputMode="numeric"
              value={legalDocument}
              onChange={(event) => setLegalDocument(event.target.value)}
            />
          </div>
          <div className="grid gap-2 sm:col-span-2">
            <Label htmlFor="pix-legal-name">Razão social</Label>
            <Input
              id="pix-legal-name"
              value={legalName}
              onChange={(event) => setLegalName(event.target.value)}
            />
          </div>
          <Button
            type="submit"
            variant="outline"
            className="min-h-11 sm:col-span-2"
            disabled={mutation.isPending || !reason.trim() || !accountRef || !legalName}
          >
            Criar conta
          </Button>
        </form>
      ) : null}

      {chosen.map((account) => (
        <section key={account.id} className="space-y-3 border-t border-border/55 pt-3">
          <div className="flex flex-wrap items-center gap-2">
            <span className="text-sm font-medium capitalize text-foreground">
              {account.gateway}
            </span>
            <StatusBadge tone={account.status === "active" ? "success" : "neutral"}>
              {PIX_ACCOUNT_STATUS_LABEL[account.status]}
            </StatusBadge>
          </div>
          <p className="break-words text-xs text-muted-foreground">
            {account.legalName} · CNPJ {account.legalDocument} · conta {account.accountRef}
          </p>
          <p className="break-words text-xs text-muted-foreground">
            Webhook a cadastrar no gateway: {account.webhookPath}
          </p>
          {account.status === "closed" ? null : (
            <>
              <SecretForm
                account={account}
                reason={reason}
                pending={mutation.isPending}
                onSave={(kind, value) =>
                  mutation.mutate(() =>
                    savePixSecret(restaurantId, account.id, kind, value, reason),
                  )
                }
              />
              <div className="flex flex-wrap gap-2">
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  disabled={mutation.isPending || !reason.trim() || account.status === "active"}
                  onClick={() =>
                    mutation.mutate(() =>
                      setPixAccountStatus(restaurantId, account.id, "active", reason),
                    )
                  }
                >
                  Ativar
                </Button>
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11"
                  disabled={mutation.isPending || !reason.trim() || account.status !== "active"}
                  onClick={() =>
                    mutation.mutate(() =>
                      setPixAccountStatus(restaurantId, account.id, "suspended", reason),
                    )
                  }
                >
                  Suspender
                </Button>
              </div>
            </>
          )}
        </section>
      ))}

      {message ? (
        <p role="status" className="text-sm text-muted-foreground">
          {message}
        </p>
      ) : null}
    </GlassCard>
  );
}
