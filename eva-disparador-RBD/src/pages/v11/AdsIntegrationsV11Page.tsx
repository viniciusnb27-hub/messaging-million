import { useState, type ReactNode } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import {
  ArrowUpRight,
  BadgeCheck,
  CircleDollarSign,
  KeyRound,
  Megaphone,
  MessageCircle,
  PlugZap,
  Power,
  RefreshCw,
  Target,
  TrendingUp,
} from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import {
  DirectoriaPageHeader,
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
} from "@/components/eva/ds";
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
import { Textarea } from "@/components/ui/textarea";
import { toast } from "sonner";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  adsMessage,
  CHANNEL_INFO,
  CONNECTION_LABEL,
  connectionState,
  CREDENTIAL_LABELS,
  credentialText,
  fetchAcquisitionReadiness,
  fetchAdsIntegrationsStatus,
  FLAG_LABELS,
  formatDateTime,
  PHASE_OFF_CHANNELS,
  PHASE_OFF_LABEL,
  PHASE_OFF_READINESS,
  READINESS_LABELS,
  readinessSummary,
  removeAdsCredential,
  saveAdsCredential,
  setAdsFlag,
  spendByChannel,
  testAdsConnection,
  validateCredentialInput,
  validateReason,
  type AdsChannel,
  type AdsChannelStatus,
  type AdsCredential,
  type AdsFlag,
  type AdsTestResult,
} from "@/lib/eva/ads-integrations";
import { businessDateOnly, businessDatePlusDays } from "@/lib/eva/business-date";
import { fetchRoasReport } from "@/lib/eva/roas";
import { formatMoneyCents } from "@/lib/eva/v11/format";

const CHANNEL_ICON: Record<AdsChannel, typeof Megaphone> = {
  meta_ads: Megaphone,
  google_ads: Target,
  conversions: BadgeCheck,
  whatsapp_cloud: MessageCircle,
};

const FORBIDDEN = adsMessage("ads_integrations_forbidden");

type FlagTarget = { flag: AdsFlag; enable: boolean };

function Line({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="grid gap-1 border-t border-border/55 py-2 first:border-t-0 sm:grid-cols-[10rem_minmax(0,1fr)] sm:gap-3">
      <dt className="text-xs font-medium text-muted-foreground">{label}</dt>
      <dd className="min-w-0 break-words text-sm">{children}</dd>
    </div>
  );
}

function ReasonField({
  id,
  value,
  onChange,
}: {
  id: string;
  value: string;
  onChange: (value: string) => void;
}) {
  return (
    <div className="grid gap-2">
      <Label htmlFor={id}>Motivo (fica registrado)</Label>
      <Textarea
        id={id}
        value={value}
        rows={2}
        maxLength={300}
        onChange={(event) => onChange(event.target.value)}
      />
    </div>
  );
}

function ChannelCard({
  status: rawStatus,
  credentialFilter,
  diretoria,
  testing,
  testResult,
  onTest,
  onFlag,
  onCredential,
}: {
  status: AdsChannelStatus;
  credentialFilter?: (secretName: string) => boolean;
  diretoria: boolean;
  testing: boolean;
  testResult: AdsTestResult | undefined;
  onTest: () => void;
  onFlag: (target: FlagTarget) => void;
  onCredential: (credential: AdsCredential) => void;
}) {
  const status = credentialFilter
    ? {
        ...rawStatus,
        credentials: rawStatus.credentials.filter((c) => credentialFilter(c.secretName)),
      }
    : rawStatus;
  const info = CHANNEL_INFO[status.channel];
  const Icon = CHANNEL_ICON[status.channel];
  const state = CONNECTION_LABEL[connectionState(status)];
  const sources = status.lastCheck?.sources ?? {};
  return (
    <GlassCard as="article" className="flex min-w-0 flex-col gap-4 p-4 sm:p-6">
      <header className="flex flex-wrap items-start justify-between gap-3">
        <div className="flex min-w-0 items-start gap-3">
          <div className="eva-tone-info grid size-11 shrink-0 place-items-center rounded-2xl border">
            <Icon className="size-5" aria-hidden="true" />
          </div>
          <div className="min-w-0">
            <h2 className="text-xl font-semibold">{info.title}</h2>
            <p className="mt-1 text-sm text-muted-foreground">{info.description}</p>
          </div>
        </div>
        {PHASE_OFF_CHANNELS.includes(status.channel) ? (
          <StatusBadge tone="neutral">{PHASE_OFF_LABEL}</StatusBadge>
        ) : (
          <StatusBadge tone={state.tone}>{state.label}</StatusBadge>
        )}
      </header>

      <dl>
        <Line label="Última sincronização">{formatDateTime(status.lastSyncAt)}</Line>
        <Line label="Último erro">
          {status.lastError ? (
            <span>
              {adsMessage(status.lastError.code)}{" "}
              <span className="text-muted-foreground">({formatDateTime(status.lastError.at)})</span>
            </span>
          ) : (
            "Nenhum"
          )}
        </Line>
        <Line label="Último teste">
          {status.lastCheck
            ? `${status.lastCheck.ok ? "Deu certo" : "Falhou"} em ${formatDateTime(status.lastCheck.checkedAt)}`
            : "Ainda não testado"}
        </Line>
      </dl>

      <section aria-label={`Chaves de ${info.title}`} className="grid gap-2">
        <h3 className="text-sm font-semibold">Chave do canal</h3>
        <ul className="grid gap-2">
          {status.flags.map((flag) => (
            <li
              key={flag.key}
              className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-border/60 p-3"
            >
              <div className="min-w-0">
                <p className="text-sm font-medium">{FLAG_LABELS[flag.key] ?? flag.key}</p>
                <StatusBadge tone={flag.enabled ? "success" : "neutral"} className="mt-1">
                  {flag.enabled ? "Ligada" : "Desligada"}
                </StatusBadge>
              </div>
              {diretoria ? (
                <Button
                  variant={flag.enabled ? "outline" : "default"}
                  className="min-h-11"
                  onClick={() => onFlag({ flag, enable: !flag.enabled })}
                >
                  <Power aria-hidden="true" />
                  {flag.enabled ? "Desligar" : "Ligar"}
                </Button>
              ) : null}
            </li>
          ))}
        </ul>
      </section>

      <section aria-label={`Credenciais de ${info.title}`} className="grid gap-2">
        <h3 className="text-sm font-semibold">Credenciais</h3>
        <ul className="grid gap-2">
          {status.credentials.map((credential) => {
            const label = CREDENTIAL_LABELS[credential.secretName]?.label ?? credential.secretName;
            return (
              <li
                key={credential.secretName}
                className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-border/60 p-3"
              >
                <div className="min-w-0">
                  <p className="text-sm font-medium">{label}</p>
                  <p className="text-xs text-muted-foreground">
                    {credentialText(credential, sources[credential.secretName])}
                  </p>
                </div>
                {diretoria ? (
                  <Button
                    variant="outline"
                    className="min-h-11"
                    aria-label={`${credential.configured ? "Trocar" : "Colar"}: ${label}`}
                    onClick={() => onCredential(credential)}
                  >
                    <KeyRound aria-hidden="true" />
                    {credential.configured ? "Trocar" : "Colar"}
                  </Button>
                ) : null}
              </li>
            );
          })}
        </ul>
      </section>

      {testResult ? (
        <p
          role="status"
          className={`rounded-2xl border p-3 text-sm ${testResult.ok ? "eva-tone-success" : "eva-tone-warning"}`}
        >
          {testResult.message}
        </p>
      ) : null}

      <div className="mt-auto flex flex-col gap-2 sm:flex-row sm:flex-wrap">
        {diretoria ? (
          <Button className="min-h-11" onClick={onTest} disabled={testing}>
            <PlugZap className={testing ? "animate-pulse" : undefined} aria-hidden="true" />
            {testing ? "Testando…" : "Testar conexão"}
          </Button>
        ) : (
          <p className="text-xs text-muted-foreground">
            Conectar, ligar e testar ficam com a Diretoria.
          </p>
        )}
        {status.channel === "meta_ads" || status.channel === "google_ads" ? (
          <Button asChild variant="outline" className="min-h-11">
            <Link to="/crm/aquisicao">
              Ver campanhas
              <ArrowUpRight aria-hidden="true" />
            </Link>
          </Button>
        ) : null}
      </div>
    </GlassCard>
  );
}

const READINESS_STATE_TEXT = {
  connected: "Recebendo contatos",
  unknown: "Configurado, sem contato ainda",
  not_configured: "Não configurado",
  error: "Com erro",
} as const;

function ReadinessCard({ empresaId }: { empresaId: string }) {
  const readiness = useQuery({
    queryKey: ["eva-v11", "ads-readiness", empresaId],
    queryFn: () => fetchAcquisitionReadiness(empresaId),
  });
  const summary = readiness.data ? readinessSummary(readiness.data) : null;
  return (
    <GlassCard as="section" aria-label="Prontidão da captação" className="grid gap-3 p-4 sm:p-6">
      <header className="flex flex-wrap items-center justify-between gap-3">
        <div className="min-w-0">
          <h2 className="text-xl font-semibold">Prontidão da captação</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Por onde os contatos dos anúncios entram e o que ainda falta para funcionar.
          </p>
        </div>
        {summary ? <StatusBadge tone={summary.tone}>{summary.title}</StatusBadge> : null}
      </header>
      {readiness.isLoading ? (
        <LoadingState label="Verificando a captação" />
      ) : readiness.isError ? (
        <ErrorDataState
          message={readiness.error?.message}
          onRetry={() => void readiness.refetch()}
        />
      ) : !readiness.data || readiness.data.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          Nenhuma entrada de contatos cadastrada ainda.
        </p>
      ) : (
        <>
          {summary && summary.reasons.length > 0 ? (
            <ul
              role="list"
              className={`grid gap-1 rounded-2xl border p-3 text-sm ${summary.tone === "danger" ? "eva-tone-danger" : "eva-tone-warning"}`}
            >
              {summary.reasons.map((reason) => (
                <li key={reason}>{reason}</li>
              ))}
            </ul>
          ) : null}
          <ul className="grid gap-2 sm:grid-cols-2">
            {readiness.data.map((item) => (
              <li
                key={item.key}
                className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-border/60 p-3"
              >
                <div className="min-w-0">
                  <p className="text-sm font-medium">{READINESS_LABELS[item.key]}</p>
                  <p className="text-xs text-muted-foreground">
                    {PHASE_OFF_READINESS.includes(item.key)
                      ? "Fica para uma próxima fase."
                      : `Última entrada: ${formatDateTime(item.lastLeadAt)}`}
                  </p>
                </div>
                <StatusBadge
                  tone={
                    PHASE_OFF_READINESS.includes(item.key)
                      ? "neutral"
                      : item.state === "connected"
                        ? "success"
                        : item.state === "error"
                          ? "danger"
                          : item.state === "unknown"
                            ? "warning"
                            : "neutral"
                  }
                >
                  {PHASE_OFF_READINESS.includes(item.key)
                    ? PHASE_OFF_LABEL
                    : READINESS_STATE_TEXT[item.state]}
                </StatusBadge>
              </li>
            ))}
            <li className="flex flex-wrap items-center justify-between gap-2 rounded-2xl border border-border/60 p-3">
              <div className="min-w-0">
                <p className="text-sm font-medium">WhatsApp oficial</p>
                <p className="text-xs text-muted-foreground">Fica para uma próxima fase.</p>
              </div>
              <StatusBadge tone="neutral">{PHASE_OFF_LABEL}</StatusBadge>
            </li>
          </ul>
        </>
      )}
    </GlassCard>
  );
}

type EmbeddedProps = {
  /** Dentro de um cartão de Integrações: só estes canais, sem cabeçalho nem gasto. */
  only?: readonly AdsChannel[];
  /** Mostra só as credenciais cujo nome passa neste filtro. */
  credentialFilter?: (secretName: string) => boolean;
};

export default function AdsIntegrationsV11Page({ only, credentialFilter }: EmbeddedProps = {}) {
  const embedded = Boolean(only);
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const queryClient = useQueryClient();

  const status = useQuery({
    queryKey: ["eva-v11", "ads-integrations", empresaId],
    enabled: Boolean(empresaId),
    queryFn: () => fetchAdsIntegrationsStatus(empresaId!),
  });
  const today = businessDateOnly();
  const weekStart = businessDatePlusDays(-6);
  const spendToday = useQuery({
    queryKey: ["eva-v11", "ads-integrations-spend", empresaId, today, today],
    enabled: Boolean(empresaId) && status.isSuccess,
    queryFn: () => fetchRoasReport(empresaId!, today, today),
  });
  const spendWeek = useQuery({
    queryKey: ["eva-v11", "ads-integrations-spend", empresaId, weekStart, today],
    enabled: Boolean(empresaId) && status.isSuccess,
    queryFn: () => fetchRoasReport(empresaId!, weekStart, today),
  });

  const [flagTarget, setFlagTarget] = useState<FlagTarget | null>(null);
  const [credential, setCredential] = useState<AdsCredential | null>(null);
  const [value, setValue] = useState("");
  const [reason, setReason] = useState("");
  const [formError, setFormError] = useState<string | null>(null);
  const [tests, setTests] = useState<Partial<Record<AdsChannel, AdsTestResult>>>({});

  const refresh = () =>
    queryClient.invalidateQueries({ queryKey: ["eva-v11", "ads-integrations", empresaId] });
  const closeDialogs = () => {
    setFlagTarget(null);
    setCredential(null);
    setValue("");
    setReason("");
    setFormError(null);
  };
  const onFailure = (error: unknown) =>
    setFormError(error instanceof Error ? error.message : "Não foi possível concluir.");

  const flagMutation = useMutation({
    mutationFn: (target: FlagTarget) =>
      setAdsFlag({
        empresaId: empresaId!,
        flagKey: target.flag.key,
        enabled: target.enable,
        reason,
      }),
    onSuccess: (_data, target) => {
      toast.success(target.enable ? "Chave ligada" : "Chave desligada");
      closeDialogs();
      void refresh();
    },
    onError: onFailure,
  });
  const saveMutation = useMutation({
    mutationFn: (target: AdsCredential) =>
      saveAdsCredential({ empresaId: empresaId!, secretName: target.secretName, value, reason }),
    onSuccess: () => {
      toast.success("Credencial salva com segurança");
      closeDialogs();
      void refresh();
    },
    onError: onFailure,
  });
  const removeMutation = useMutation({
    mutationFn: (target: AdsCredential) =>
      removeAdsCredential({ empresaId: empresaId!, secretName: target.secretName, reason }),
    onSuccess: () => {
      toast.success("Valor salvo apagado");
      closeDialogs();
      void refresh();
    },
    onError: onFailure,
  });
  const testMutation = useMutation({
    mutationFn: (channel: AdsChannel) => testAdsConnection(empresaId!, channel),
    onSuccess: (result, channel) => {
      setTests((current) => ({ ...current, [channel]: result }));
      void refresh();
    },
    onError: (error, channel) =>
      setTests((current) => ({
        ...current,
        [channel]: {
          ok: false,
          state: "error",
          reason: "request_failed",
          message: error instanceof Error ? error.message : "Não foi possível testar agora.",
        },
      })),
  });

  if (runtime.isLoading || (status.isLoading && Boolean(empresaId)))
    return (
      <div className="space-y-6 pb-10">
        <LoadingState label="Carregando anúncios" />
      </div>
    );
  if (!empresaId || status.error?.message === FORBIDDEN)
    return <OwnerOnlyNotice title="Acesso restrito à gestão da empresa" />;
  if (status.isError || !status.data)
    return (
      <div className="pb-10">
        <ErrorDataState message={status.error?.message} onRetry={() => void status.refetch()} />
      </div>
    );

  const data = status.data;
  const spendMissing = spendToday.isError || spendWeek.isError;
  const spendValue = (report: typeof spendToday, channel: string) =>
    report.isLoading
      ? "…"
      : report.isError
        ? "—"
        : formatMoneyCents(spendByChannel(report.data, channel));
  const submitting = flagMutation.isPending || saveMutation.isPending || removeMutation.isPending;
  const credentialInfo = credential ? CREDENTIAL_LABELS[credential.secretName] : undefined;

  return (
    <div className="min-w-0 space-y-6 pb-10" data-testid="ads-integrations-page">
      {embedded ? null : (
        <DirectoriaPageHeader
          eyebrow="Integrações"
          title="Anúncios"
          description="Meta Ads, Google Ads, Conversões e WhatsApp oficial num lugar só: status, credenciais, chaves e teste de conexão."
          actions={
            <>
              <Button asChild className="min-h-11">
                <Link to="/crm/aquisicao">
                  <TrendingUp aria-hidden="true" />
                  ROI e campanhas
                </Link>
              </Button>
              <Button variant="outline" className="min-h-11" onClick={() => void status.refetch()}>
                <RefreshCw aria-hidden="true" />
                Atualizar
              </Button>
            </>
          }
          meta={[
            {
              label: "Acesso",
              value: data.diretoria ? "Diretoria" : "Somente leitura",
              tone: data.diretoria ? "success" : "neutral",
            },
            { label: "Atualizado", value: formatDateTime(data.generatedAt, "agora") },
          ]}
        />
      )}

      {embedded ? null : <ReadinessCard empresaId={empresaId} />}

      {embedded ? null : (
        <section aria-label="Gasto com anúncios" className="grid gap-3">
          <KpiGrid>
            <KpiCard
              label="Meta hoje"
              value={spendValue(spendToday, "ANUNCIO_META")}
              icon={CircleDollarSign}
              tone="info"
            />
            <KpiCard
              label="Meta 7 dias"
              value={spendValue(spendWeek, "ANUNCIO_META")}
              icon={CircleDollarSign}
              tone="info"
            />
            <KpiCard
              label="Google hoje"
              value={spendValue(spendToday, "ANUNCIO_GOOGLE")}
              icon={CircleDollarSign}
              tone="info"
            />
            <KpiCard
              label="Google 7 dias"
              value={spendValue(spendWeek, "ANUNCIO_GOOGLE")}
              icon={CircleDollarSign}
              tone="info"
            />
          </KpiGrid>
          <GlassCard className="flex flex-col gap-3 p-4 sm:flex-row sm:items-center sm:justify-between">
            <p className="text-sm text-muted-foreground">
              {spendMissing
                ? "O gasto não chegou agora; os cartões abaixo seguem valendo."
                : "Gasto do mesmo relatório do ROI (dia de São Paulo), lançado à mão ou importado das contas."}
            </p>
            {data.spendFlag ? (
              <div className="flex flex-wrap items-center gap-2">
                <StatusBadge tone={data.spendFlag.enabled ? "success" : "neutral"}>
                  {data.spendFlag.enabled ? "Importação ligada" : "Importação desligada"}
                </StatusBadge>
                {data.diretoria ? (
                  <Button
                    variant="outline"
                    className="min-h-11"
                    onClick={() =>
                      setFlagTarget({ flag: data.spendFlag!, enable: !data.spendFlag!.enabled })
                    }
                  >
                    <Power aria-hidden="true" />
                    {data.spendFlag.enabled ? "Desligar importação" : "Ligar importação"}
                  </Button>
                ) : null}
              </div>
            ) : null}
          </GlassCard>
        </section>
      )}

      <div className={embedded ? "grid min-w-0 gap-4" : "grid min-w-0 gap-4 xl:grid-cols-2"}>
        {data.channels
          .filter((channel) => !only || only.includes(channel.channel))
          .map((channel) => (
            <ChannelCard
              key={channel.channel}
              status={channel}
              credentialFilter={credentialFilter}
              diretoria={data.diretoria}
              testing={testMutation.isPending && testMutation.variables === channel.channel}
              testResult={tests[channel.channel]}
              onTest={() => testMutation.mutate(channel.channel)}
              onFlag={setFlagTarget}
              onCredential={setCredential}
            />
          ))}
      </div>

      <Dialog open={flagTarget !== null} onOpenChange={(open) => (open ? null : closeDialogs())}>
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <DialogHeader>
            <DialogTitle>{flagTarget?.enable ? "Ligar a chave" : "Desligar a chave"}</DialogTitle>
            <DialogDescription>
              {flagTarget ? (FLAG_LABELS[flagTarget.flag.key] ?? flagTarget.flag.key) : ""}.{" "}
              {flagTarget?.enable
                ? "A Eva passa a usar este canal com as credenciais salvas."
                : "A Eva para de usar este canal; nada é apagado."}
            </DialogDescription>
          </DialogHeader>
          <form
            className="grid gap-4"
            onSubmit={(event) => {
              event.preventDefault();
              const problem = validateReason(reason);
              if (problem) return setFormError(problem);
              if (flagTarget) flagMutation.mutate(flagTarget);
            }}
          >
            <ReasonField id="ads-flag-reason" value={reason} onChange={setReason} />
            {formError ? (
              <p role="alert" className="text-sm text-destructive">
                {formError}
              </p>
            ) : null}
            <DialogFooter className="gap-2">
              <Button type="button" variant="outline" className="min-h-11" onClick={closeDialogs}>
                Cancelar
              </Button>
              <Button
                type="submit"
                className="min-h-11"
                variant={flagTarget?.enable ? "default" : "destructive"}
                disabled={submitting}
              >
                {flagTarget?.enable ? "Ligar" : "Desligar"}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>

      <Dialog open={credential !== null} onOpenChange={(open) => (open ? null : closeDialogs())}>
        <DialogContent className="max-w-[calc(100vw-2rem)] sm:max-w-md">
          <DialogHeader>
            <DialogTitle>{credentialInfo?.label ?? "Credencial"}</DialogTitle>
            <DialogDescription>
              {credentialInfo?.hint} O valor vai cifrado para o cofre do Supabase e nunca volta para
              a tela; depois aparecem só a data e os 4 últimos caracteres.
            </DialogDescription>
          </DialogHeader>
          <form
            className="grid gap-4"
            autoComplete="off"
            onSubmit={(event) => {
              event.preventDefault();
              if (!credential) return;
              const problem = validateCredentialInput(credential, value) ?? validateReason(reason);
              if (problem) return setFormError(problem);
              saveMutation.mutate(credential);
            }}
          >
            <div className="grid gap-2">
              <Label htmlFor="ads-credential-value">Valor</Label>
              <Input
                id="ads-credential-value"
                type={credential?.kind === "id" ? "text" : "password"}
                inputMode={credential?.kind === "id" ? "numeric" : undefined}
                autoComplete="off"
                spellCheck={false}
                value={value}
                onChange={(event) => setValue(event.target.value)}
              />
              {credential?.configured ? (
                <p className="text-xs text-muted-foreground">{credentialText(credential)}</p>
              ) : null}
            </div>
            <ReasonField id="ads-credential-reason" value={reason} onChange={setReason} />
            {formError ? (
              <p role="alert" className="text-sm text-destructive">
                {formError}
              </p>
            ) : null}
            <DialogFooter className="gap-2">
              {credential?.configured ? (
                <Button
                  type="button"
                  variant="outline"
                  className="min-h-11 sm:mr-auto"
                  disabled={submitting}
                  onClick={() => {
                    const problem = validateReason(reason);
                    if (problem) return setFormError(problem);
                    removeMutation.mutate(credential);
                  }}
                >
                  Apagar valor salvo
                </Button>
              ) : null}
              <Button type="button" variant="outline" className="min-h-11" onClick={closeDialogs}>
                Cancelar
              </Button>
              <Button type="submit" className="min-h-11" disabled={submitting}>
                Salvar
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </div>
  );
}
