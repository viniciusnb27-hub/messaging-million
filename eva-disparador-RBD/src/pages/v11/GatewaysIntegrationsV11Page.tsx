import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Building2, Copy, KeyRound, Plus, RefreshCw } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { DirectoriaPageHeader, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  cnpjIsValid,
  buildCompositeCredential,
  accountRefLabel,
  buildPaglogCredential,
  COMPOSITE_ADAPTER_LABEL,
  COMPOSITE_GATEWAYS,
  compositeGateway,
  createGatewayAccount,
  ENVIRONMENT_LABEL,
  fetchGatewayContas,
  formatDateTime,
  GATEWAY_FLAG,
  isProviderEnabled,
  PAGLOG_ADAPTER_LABEL,
  PAGLOG_CODE,
  paglogWebhookUrl,
  saveGatewayToken,
  STATUS_LABEL,
  validateCompositeCredential,
  validatePaglogCredential,
  validateReason,
  validateToken,
  type CredentialValues,
  type GatewayAccount,
  type GatewayEmpresa,
  type GatewayEnvironment,
  type GatewayProvider,
  isDefaultAccountOwner,
} from "@/lib/eva/gateways";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";

type NewAccountForm = {
  gateway: string;
  environment: GatewayEnvironment;
  legalDocument: string;
  legalName: string;
  accountRef: string;
  webhookToken: string;
};
const EMPTY_FORM: NewAccountForm = {
  gateway: "asaas",
  environment: "sandbox",
  legalDocument: "",
  legalName: "",
  accountRef: "",
  webhookToken: "",
};

function ReasonField({
  id,
  value,
  onChange,
}: {
  id: string;
  value: string;
  onChange: (v: string) => void;
}) {
  return (
    <div className="grid gap-2">
      <Label htmlFor={id}>Motivo (fica registrado)</Label>
      <Textarea
        id={id}
        rows={2}
        maxLength={300}
        value={value}
        onChange={(e) => onChange(e.target.value)}
      />
    </div>
  );
}

function CopyWebhook({ url }: { url: string }) {
  return (
    <div className="flex flex-wrap items-center gap-2">
      <code className="min-w-0 break-all rounded bg-muted px-2 py-1 text-xs">{url}</code>
      <Button
        type="button"
        variant="outline"
        size="sm"
        className="min-h-11"
        onClick={() => {
          void navigator.clipboard
            ?.writeText(url)
            .then(() => toast.success("Endereço do webhook copiado"))
            .catch(() => toast.error("Não foi possível copiar; selecione o texto."));
        }}
      >
        <Copy aria-hidden="true" />
        Copiar
      </Button>
    </div>
  );
}

function ProviderPanel({
  code,
  name,
  adapterLabel,
  provider,
  empresas,
}: {
  code: string;
  name: string;
  adapterLabel: string;
  provider: GatewayProvider | undefined;
  empresas: GatewayEmpresa[];
}) {
  const accounts = empresas.flatMap((e) => e.accounts.filter((a) => a.gateway === code));
  return (
    <GlassCard className="p-4">
      <div className="space-y-2" data-testid={`${code}-panel`}>
        <h2 className="text-base font-semibold">{name}</h2>
        <div className="flex flex-wrap gap-2">
          <StatusBadge tone={provider?.enabled ? "success" : "neutral"}>
            {provider
              ? provider.enabled
                ? "Provedor ligado"
                : "Provedor desligado"
              : "Fora do catálogo"}
          </StatusBadge>
          <StatusBadge tone="neutral">{adapterLabel}</StatusBadge>
        </div>
        {accounts.length === 0 ? (
          <p className="text-sm text-muted-foreground">Nenhuma conta {name} cadastrada.</p>
        ) : (
          <ul className="space-y-1 text-sm">
            {accounts.map((a) => (
              <li key={a.id} data-testid={`${code}-account-${a.id}`}>
                {ENVIRONMENT_LABEL[a.environment]} · conta {a.accountRef ?? "sem identificador"} ·{" "}
                {a.secret ? "token configurado" : "sem token"} ·{" "}
                {a.webhookTokenConfigured ? "token do webhook configurado" : "sem token do webhook"}
              </li>
            ))}
          </ul>
        )}
        <p className="text-xs text-muted-foreground">
          O adapter só liga depois da documentação e do sandbox oficiais da {name}. A tela não ativa
          conta de provedor desligado.
        </p>
      </div>
    </GlassCard>
  );
}

function AccountRow({
  account,
  providerEnabled,
  onToken,
}: {
  account: GatewayAccount;
  providerEnabled: boolean;
  onToken: () => void;
}) {
  const off = !providerEnabled;
  const webhookUrl = account.gateway === PAGLOG_CODE ? paglogWebhookUrl(account.accountRef) : null;
  // Paglog, Stark e C6 guardam uma credencial composta: nunca mostramos o final dela.
  const composite = account.gateway === PAGLOG_CODE || compositeGateway(account.gateway) !== null;
  return (
    <li className="grid gap-2 border-t border-border/55 py-3 first:border-t-0 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center">
      <div className="min-w-0 space-y-1">
        <div className="flex flex-wrap items-center gap-2">
          <span className="font-medium capitalize">{account.gateway}</span>
          <StatusBadge tone={account.status === "active" && !off ? "success" : "neutral"}>
            {off ? "Provedor desligado" : STATUS_LABEL[account.status]}
          </StatusBadge>
          <span className="text-xs text-muted-foreground">
            {ENVIRONMENT_LABEL[account.environment]}
          </span>
        </div>
        {off ? (
          <p className="text-xs text-muted-foreground" data-testid={`gateway-off-${account.id}`}>
            Provedor desligado: esta conta não cobra nem recebe (status no banco:{" "}
            {STATUS_LABEL[account.status].toLowerCase()}). Não dá para ativar por aqui.
          </p>
        ) : null}
        <p className="break-words text-xs text-muted-foreground">
          {account.legalName}
          {account.legalDocument ? ` · CNPJ ${account.legalDocument}` : ""}
          {account.accountRef ? ` · conta ${account.accountRef}` : ""}
        </p>
        <p className="text-xs" data-testid={`gateway-secret-${account.id}`}>
          {account.secret
            ? `${composite ? "Credencial salva" : "Token salvo"} em ${formatDateTime(
                account.secret.setAt,
                "data desconhecida",
              )} por ${account.secret.setBy ?? "—"}${
                composite ? "" : ` · final ${account.secret.last4}`
              }`
            : composite
              ? "Sem credencial salva"
              : "Sem token salvo"}
        </p>
        <p className="text-xs" data-testid={`gateway-webhook-token-${account.id}`}>
          {account.webhookTokenConfigured
            ? "Token do webhook configurado"
            : "Token do webhook não configurado"}
        </p>
        {account.gateway === PAGLOG_CODE ? (
          webhookUrl ? (
            <CopyWebhook url={webhookUrl} />
          ) : (
            <p
              className="text-xs text-muted-foreground"
              data-testid={`gateway-webhook-${account.id}`}
            >
              Endereço do webhook indisponível: falta o identificador da conta ou a URL do projeto.
            </p>
          )
        ) : null}
      </div>
      {account.status !== "closed" ? (
        <Button variant="outline" className="min-h-11" onClick={onToken}>
          <KeyRound aria-hidden="true" />
          {composite
            ? account.secret
              ? "Trocar credencial"
              : "Cadastrar credencial"
            : account.secret
              ? "Trocar token"
              : "Cadastrar token"}
        </Button>
      ) : null}
    </li>
  );
}

/**
 * Integrações → Gateways: gateway de pagamento por empresa/CNPJ (Diretoria). Cada empresa
 * pode ter a própria conta de cobrança (Asaas ou o gateway alternativo, desligado). A conta
 * padrão (Asaas de hoje) é da MOBIMEDICAL, CNPJ 67.043.320/0001-08, e só ela cobra por essa conta;
 * empresa sem conta própria ativa não cobra (o checkout recusa). O token vai direto para o cofre
 * (Vault) e nunca volta para a tela.
 */
export default function GatewaysIntegrationsV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const allowed = context?.ownerCLevel === true && hasEvaV11Flag(context, GATEWAY_FLAG);
  const empresaId = allowed ? (context?.empresaId ?? null) : null;
  const queryClient = useQueryClient();

  const contas = useQuery({
    queryKey: ["eva-v11", "gateways", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () => fetchGatewayContas(empresaId!),
  });

  const [newFor, setNewFor] = useState<GatewayEmpresa | null>(null);
  const [form, setForm] = useState<NewAccountForm>(EMPTY_FORM);
  const [tokenFor, setTokenFor] = useState<GatewayAccount | null>(null);
  const [token, setToken] = useState("");
  const [pgEmail, setPgEmail] = useState("");
  const [pgPassword, setPgPassword] = useState("");
  const [cred, setCred] = useState<CredentialValues>({});
  const [credFiles, setCredFiles] = useState<Record<string, string>>({});
  const [reason, setReason] = useState("");
  const [formError, setFormError] = useState<string | null>(null);

  const close = () => {
    setNewFor(null);
    setTokenFor(null);
    setForm(EMPTY_FORM);
    setToken("");
    setPgEmail("");
    setPgPassword("");
    setCred({});
    setCredFiles({});
    setReason("");
    setFormError(null);
  };
  const refresh = () =>
    queryClient.invalidateQueries({ queryKey: ["eva-v11", "gateways", empresaId] });
  const onFailure = (error: unknown) =>
    setFormError(error instanceof Error ? error.message : "Não foi possível concluir.");

  const createMutation = useMutation({
    mutationFn: (target: GatewayEmpresa) =>
      createGatewayAccount({ empresaId: target.id, ...form, reason }),
    onSuccess: () => {
      toast.success("Conta de cobrança cadastrada (rascunho)");
      close();
      void refresh();
    },
    onError: onFailure,
  });
  const isCredential = (account: GatewayAccount) =>
    account.gateway === PAGLOG_CODE || compositeGateway(account.gateway) !== null;
  const tokenSecret = (account: GatewayAccount) =>
    account.gateway === PAGLOG_CODE
      ? buildPaglogCredential(pgEmail, pgPassword)
      : compositeGateway(account.gateway)
        ? buildCompositeCredential(account.gateway, cred)
        : token;
  const tokenMutation = useMutation({
    mutationFn: (target: GatewayAccount) =>
      saveGatewayToken({
        empresaId: empresaId!,
        billingAccountId: target.id,
        token: tokenSecret(target),
        reason,
      }),
    // Senha, chaves e certificados somem do navegador ao salvar, com sucesso ou erro; nada é
    // guardado nem logado.
    onSettled: () => {
      setPgPassword("");
      setCred({});
      setCredFiles({});
    },
    onSuccess: () => {
      toast.success(
        tokenFor && isCredential(tokenFor) ? "Credencial salva no cofre" : "Token salvo no cofre",
      );
      close();
      void refresh();
    },
    onError: onFailure,
  });

  if (runtime.isLoading) return <LoadingState label="Carregando gateways" />;
  if (!allowed || !empresaId)
    return <OwnerOnlyNotice title="Gateways por empresa: só a Diretoria, com a função ligada" />;
  if (contas.isLoading) return <LoadingState label="Carregando gateways" />;
  if (contas.isError || !contas.data)
    return <ErrorDataState message={contas.error?.message} onRetry={() => void contas.refetch()} />;

  const data = contas.data;
  const isPaglogToken = tokenFor?.gateway === PAGLOG_CODE;
  const tokenComposite = compositeGateway(tokenFor?.gateway);
  const isCredentialDialog = isPaglogToken || tokenComposite !== null;
  const submitting = createMutation.isPending || tokenMutation.isPending;

  return (
    <div className="min-w-0 space-y-6 pb-10" data-testid="gateways-page">
      <DirectoriaPageHeader
        eyebrow="Integrações"
        title="Gateways"
        description="Conta de cobrança por empresa/CNPJ. Conta padrão: Asaas da MobiMedical, só para a MobiMedical. As outras empresas cobram pela própria conta."
        actions={
          <Button variant="outline" className="min-h-11" onClick={() => void contas.refetch()}>
            <RefreshCw aria-hidden="true" />
            Atualizar
          </Button>
        }
        meta={[
          { label: "Acesso", value: "Diretoria", tone: "success" },
          { label: "Atualizado", value: formatDateTime(data.generatedAt, "agora") },
        ]}
      />

      <GlassCard className="flex flex-wrap gap-2 p-4">
        {data.providers.map((provider) => (
          <StatusBadge key={provider.code} tone={provider.enabled ? "success" : "neutral"}>
            {provider.name}: {provider.enabled ? "disponível" : "desligado"}
          </StatusBadge>
        ))}
      </GlassCard>

      <ProviderPanel
        code={PAGLOG_CODE}
        name="Paglog"
        adapterLabel={PAGLOG_ADAPTER_LABEL}
        provider={data.providers.find((p) => p.code === PAGLOG_CODE)}
        empresas={data.empresas}
      />
      {COMPOSITE_GATEWAYS.map((gateway) => (
        <ProviderPanel
          key={gateway.code}
          code={gateway.code}
          name={gateway.name}
          adapterLabel={COMPOSITE_ADAPTER_LABEL}
          provider={data.providers.find((p) => p.code === gateway.code)}
          empresas={data.empresas}
        />
      ))}

      <div className="grid min-w-0 gap-4 xl:grid-cols-2">
        {data.empresas.map((empresa) => (
          <GlassCard
            key={empresa.id}
            as="article"
            className="flex min-w-0 flex-col gap-3 p-4 sm:p-6"
          >
            <header className="flex flex-wrap items-start justify-between gap-3">
              <div className="min-w-0">
                <h2 className="flex items-center gap-2 text-base font-semibold">
                  <Building2 aria-hidden="true" className="h-4 w-4" />
                  {empresa.name}
                </h2>
                <p className="text-xs text-muted-foreground">
                  {empresa.legalIdentity
                    ? `CNPJ confirmado ${empresa.legalIdentity.cnpj}`
                    : "CNPJ ainda não confirmado (a conta só ativa depois)"}
                </p>
                {empresa.gatewayFlag ? null : (
                  <p className="text-xs text-muted-foreground">
                    Gateway por empresa desligado nesta empresa: o token só é salvo com ele ligado.
                  </p>
                )}
              </div>
              <Button
                variant="outline"
                className="min-h-11"
                onClick={() => {
                  setNewFor(empresa);
                  setForm({
                    ...EMPTY_FORM,
                    legalDocument: empresa.legalIdentity?.cnpj ?? "",
                    legalName: empresa.legalIdentity?.legalName ?? empresa.name,
                  });
                }}
              >
                <Plus aria-hidden="true" />
                Nova conta
              </Button>
            </header>
            {empresa.accounts.length === 0 ? (
              <p className="text-sm text-muted-foreground">
                {isDefaultAccountOwner(empresa)
                  ? "Sem conta própria: cobra pela conta padrão (Asaas da MobiMedical), como hoje."
                  : "Sem conta própria: não cobra. Cadastre a conta de cobrança da empresa."}
              </p>
            ) : (
              <ul>
                {empresa.accounts.map((account) => (
                  <AccountRow
                    key={account.id}
                    account={account}
                    providerEnabled={isProviderEnabled(data.providers, account.gateway)}
                    onToken={() => setTokenFor(account)}
                  />
                ))}
              </ul>
            )}
          </GlassCard>
        ))}
      </div>

      <Dialog open={newFor !== null} onOpenChange={(open) => (open ? null : close())}>
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <DialogHeader>
            <DialogTitle>Nova conta de cobrança</DialogTitle>
            <DialogDescription>
              {newFor?.name}. Nasce em rascunho; o token entra depois, direto no cofre.
            </DialogDescription>
          </DialogHeader>
          <form
            className="grid gap-4"
            autoComplete="off"
            onSubmit={(event) => {
              event.preventDefault();
              if (!newFor) return;
              if (!cnpjIsValid(form.legalDocument)) return setFormError("CNPJ inválido.");
              if (form.legalName.trim().length < 2) return setFormError("Informe a razão social.");
              if (!/^\S{1,255}$/.test(form.accountRef.trim()))
                return setFormError(`Informe: ${accountRefLabel(form.gateway)}.`);
              const problem = validateReason(reason);
              if (problem) return setFormError(problem);
              createMutation.mutate(newFor);
            }}
          >
            <div className="grid gap-2">
              <Label htmlFor="gateway-provider">Provedor</Label>
              <Select
                value={form.gateway}
                onValueChange={(gateway) => setForm({ ...form, gateway })}
              >
                <SelectTrigger id="gateway-provider">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {data.providers.map((provider) => (
                    <SelectItem key={provider.code} value={provider.code}>
                      {provider.name}
                      {provider.enabled ? "" : " (desligado)"}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="grid gap-2">
              <Label htmlFor="gateway-environment">Ambiente</Label>
              <Select
                value={form.environment}
                onValueChange={(environment) =>
                  setForm({ ...form, environment: environment as GatewayEnvironment })
                }
              >
                <SelectTrigger id="gateway-environment">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="sandbox">{ENVIRONMENT_LABEL.sandbox}</SelectItem>
                  <SelectItem value="production">{ENVIRONMENT_LABEL.production}</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="grid gap-2">
              <Label htmlFor="gateway-cnpj">CNPJ</Label>
              <Input
                id="gateway-cnpj"
                inputMode="numeric"
                value={form.legalDocument}
                onChange={(e) => setForm({ ...form, legalDocument: e.target.value })}
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="gateway-legal-name">Razão social</Label>
              <Input
                id="gateway-legal-name"
                value={form.legalName}
                onChange={(e) => setForm({ ...form, legalName: e.target.value })}
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="gateway-account-ref">{accountRefLabel(form.gateway)}</Label>
              <Input
                id="gateway-account-ref"
                spellCheck={false}
                value={form.accountRef}
                onChange={(e) => setForm({ ...form, accountRef: e.target.value })}
              />
            </div>
            <div className="grid gap-2">
              <Label htmlFor="gateway-webhook-token">Token do webhook (opcional)</Label>
              <Input
                id="gateway-webhook-token"
                type="password"
                autoComplete="off"
                spellCheck={false}
                value={form.webhookToken}
                onChange={(e) => setForm({ ...form, webhookToken: e.target.value })}
              />
              <p className="text-xs text-muted-foreground">Só o hash sai do navegador.</p>
            </div>
            <ReasonField id="gateway-new-reason" value={reason} onChange={setReason} />
            {formError ? (
              <p role="alert" className="text-sm text-destructive">
                {formError}
              </p>
            ) : null}
            <DialogFooter className="gap-2">
              <Button type="button" variant="outline" className="min-h-11" onClick={close}>
                Cancelar
              </Button>
              <Button type="submit" className="min-h-11" disabled={submitting}>
                Cadastrar
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <Dialog open={tokenFor !== null} onOpenChange={(open) => (open ? null : close())}>
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <DialogHeader>
            <DialogTitle>
              {isCredentialDialog ? "Credencial da conta" : "Token da conta"}
            </DialogTitle>
            <DialogDescription>
              {tokenComposite
                ? "Os dados e os arquivos vão cifrados para o cofre do Supabase e nunca voltam para a tela; depois aparecem só a data e quem salvou."
                : isPaglogToken
                  ? "O e-mail e a senha vão cifrados para o cofre do Supabase e nunca voltam para a tela; depois aparecem só a data e quem salvou."
                  : "O valor vai cifrado para o cofre do Supabase e nunca volta para a tela; depois aparecem só a data, quem salvou e os 4 últimos caracteres."}
            </DialogDescription>
          </DialogHeader>
          <form
            className="grid gap-4"
            autoComplete="off"
            onSubmit={(event) => {
              event.preventDefault();
              if (!tokenFor) return;
              const problem =
                (isPaglogToken
                  ? validatePaglogCredential(pgEmail, pgPassword)
                  : tokenComposite
                    ? validateCompositeCredential(tokenComposite.code, cred)
                    : validateToken(token)) ?? validateReason(reason);
              if (problem) return setFormError(problem);
              tokenMutation.mutate(tokenFor);
            }}
          >
            {tokenComposite ? (
              tokenComposite.fields.map((field) =>
                field.kind === "pem" ? (
                  <div className="grid gap-2" key={field.key}>
                    <Label htmlFor={`gateway-cred-${field.key}`}>{field.label}</Label>
                    <Input
                      id={`gateway-cred-${field.key}`}
                      type="file"
                      accept=".pem,.crt,.cer,.key"
                      onChange={(e) => {
                        const file = e.target.files?.[0];
                        if (!file) return;
                        void file
                          .text()
                          .then((text) => {
                            setCred((current) => ({ ...current, [field.key]: text }));
                            setCredFiles((current) => ({ ...current, [field.key]: file.name }));
                          })
                          .catch(() => setFormError("Não foi possível ler o arquivo."));
                      }}
                    />
                    <p className="text-xs text-muted-foreground">
                      {credFiles[field.key]
                        ? `Arquivo lido: ${credFiles[field.key]}`
                        : "Nenhum arquivo escolhido."}{" "}
                      O conteúdo não aparece na tela.
                    </p>
                  </div>
                ) : (
                  <div className="grid gap-2" key={field.key}>
                    <Label htmlFor={`gateway-cred-${field.key}`}>{field.label}</Label>
                    <Input
                      id={`gateway-cred-${field.key}`}
                      type={field.kind === "password" ? "password" : "text"}
                      autoComplete="off"
                      spellCheck={false}
                      value={cred[field.key] ?? ""}
                      onChange={(e) =>
                        setCred((current) => ({ ...current, [field.key]: e.target.value }))
                      }
                    />
                  </div>
                ),
              )
            ) : isPaglogToken ? (
              <>
                <div className="grid gap-2">
                  <Label htmlFor="gateway-paglog-email">E-mail da conta</Label>
                  <Input
                    id="gateway-paglog-email"
                    type="email"
                    autoComplete="off"
                    spellCheck={false}
                    value={pgEmail}
                    onChange={(e) => setPgEmail(e.target.value)}
                  />
                </div>
                <div className="grid gap-2">
                  <Label htmlFor="gateway-paglog-password">Senha da conta</Label>
                  <Input
                    id="gateway-paglog-password"
                    type="password"
                    autoComplete="new-password"
                    spellCheck={false}
                    value={pgPassword}
                    onChange={(e) => setPgPassword(e.target.value)}
                  />
                </div>
              </>
            ) : (
              <div className="grid gap-2">
                <Label htmlFor="gateway-token">Token (chave de API)</Label>
                <Input
                  id="gateway-token"
                  type="password"
                  autoComplete="off"
                  spellCheck={false}
                  value={token}
                  onChange={(e) => setToken(e.target.value)}
                />
              </div>
            )}
            <ReasonField id="gateway-token-reason" value={reason} onChange={setReason} />
            {formError ? (
              <p role="alert" className="text-sm text-destructive">
                {formError}
              </p>
            ) : null}
            <DialogFooter className="gap-2">
              <Button type="button" variant="outline" className="min-h-11" onClick={close}>
                Cancelar
              </Button>
              <Button type="submit" className="min-h-11" disabled={submitting}>
                Salvar no cofre
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </div>
  );
}
