import { useEffect, useState } from "react";
import { AudioLines, ExternalLink, RefreshCw, ShieldCheck } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Alert, AlertDescription, AlertTitle } from "@/components/ui/alert";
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
import { toast } from "sonner";
import {
  useArmNextInboundVoice,
  useAuthorizeOneReactiveVoiceReply,
  useTrustedPublicDataConfiguration,
  type TrustedPublicDataConfig,
} from "@/lib/eva/v11/api";
import type { EvaIntegrationsReadinessSummary } from "@/lib/eva/v11/read-models";
import { setAutomindRequiredDays, type WarmupOverview } from "@/lib/eva/warmup-client";
import { describeError } from "@/lib/eva/conversation-errors";
import { VoiceEconomyPanel } from "./VoiceEconomyPanel";
import type { AiqfomeSnapshot } from "./use-integrations-data";
import { WarmupObservedSection } from "./WarmupObservedSection";
import { LeadBaseAffinityPanel } from "./LeadBaseAffinityPanel";
import { LeadBaseSegmentsPanel } from "./LeadBaseSegmentsPanel";
import { LeadBaseValidationPanel } from "./LeadBaseValidationPanel";
import type { UseQueryResult } from "@tanstack/react-query";

export function Line({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex items-start justify-between gap-4 border-t border-border/55 py-3 first:border-t-0 first:pt-0">
      <span className="text-sm text-muted-foreground">{label}</span>
      <span className="max-w-[60%] text-right text-sm font-medium text-foreground">{value}</span>
    </div>
  );
}

const yesNo = (value: boolean) => (value ? "Sim" : "Não");
const formatWhen = (value: string | null | undefined) => {
  if (!value) return "Nenhuma ainda";
  const date = new Date(value);
  return Number.isNaN(date.getTime())
    ? "Nenhuma ainda"
    : date.toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" });
};

// ---------------------------------------------------------------- Automind

export function AutomindPanel({
  empresaId,
  overview,
  onChanged,
}: {
  empresaId: string;
  overview: WarmupOverview | undefined;
  onChanged: () => void;
}) {
  const [days, setDays] = useState("");
  const [reason, setReason] = useState("");
  const [saving, setSaving] = useState(false);
  useEffect(() => {
    if (overview) setDays(String(overview.requiredDays));
  }, [overview]);

  if (!overview)
    return (
      <p className="text-sm text-muted-foreground">
        Não foi possível ler o aquecimento agora. Tente atualizar a página.
      </p>
    );

  const warming = overview.pool.filter((member) => member.automind.status === "enrolled").length;
  const save = async () => {
    const value = Number(days);
    if (!Number.isInteger(value) || value < 1 || value > 60)
      return toast.error("Use um número de dias entre 1 e 60.");
    if (reason.trim().length < 5) return toast.error("Escreva o motivo (pelo menos 5 letras).");
    setSaving(true);
    try {
      await setAutomindRequiredDays({ empresaId, days: value, reason: reason.trim() });
      toast.success(`Agora cada chip aquece ${value} dia(s) antes de vender.`);
      setReason("");
      onChanged();
    } catch (error) {
      toast.error(describeError(error, "Não foi possível gravar os dias."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="space-y-4" data-testid="automind-panel">
      <div>
        <Line label="Trava" value={overview.automindEnabled ? "Liberada" : "Bloqueada"} />
        <Line label="Dias de aquecimento por chip" value={String(overview.requiredDays)} />
        <Line label="Chips aquecendo agora" value={String(warming)} />
        <Line
          label="Chips liberados para venda"
          value={String(overview.pool.filter((m) => m.automind.released).length)}
        />
      </div>
      {!overview.automindEnabled ? (
        <p className="text-sm text-muted-foreground">
          Com a trava bloqueada o aquecimento não envia nada ao Automind. A liberação é feita pela
          equipe técnica.
        </p>
      ) : null}
      {overview.ownerCanManage ? (
        <div className="grid gap-3 sm:grid-cols-[8rem_minmax(0,1fr)_auto] sm:items-end">
          <div className="space-y-2">
            <Label htmlFor="automind-days">Dias</Label>
            <Input
              id="automind-days"
              inputMode="numeric"
              value={days}
              onChange={(event) => setDays(event.target.value)}
            />
          </div>
          <div className="space-y-2">
            <Label htmlFor="automind-reason">Motivo</Label>
            <Input
              id="automind-reason"
              value={reason}
              maxLength={300}
              onChange={(event) => setReason(event.target.value)}
            />
          </div>
          <Button className="min-h-11" onClick={() => void save()} disabled={saving}>
            Salvar dias
          </Button>
        </div>
      ) : null}
      <Button asChild variant="outline" className="min-h-11">
        <Link to="/warmup">Ver chips em aquecimento</Link>
      </Button>
      <WarmupObservedSection empresaId={empresaId} />
    </div>
  );
}

// ---------------------------------------------------------------- ElevenLabs

const CANARY_LABEL: Record<string, string> = {
  unknown: "Não consultado",
  unarmed: "Nenhum áudio liberado",
  armed: "Um áudio liberado, aguardando",
  consumed: "Áudio liberado já usado",
  expired: "Liberação vencida",
};

export function VoicePanel({
  empresaId,
  voice,
  onChanged,
}: {
  empresaId: string;
  voice: EvaIntegrationsReadinessSummary["voice"] | undefined;
  onChanged: () => void;
}) {
  const nextAudio = useArmNextInboundVoice(empresaId);
  const oneReply = useAuthorizeOneReactiveVoiceReply(empresaId);

  if (!voice)
    return (
      <p className="text-sm text-muted-foreground">
        Não foi possível ler o estado do áudio agora. Tente atualizar a página.
      </p>
    );
  const proven = voice.lastOutcome === "succeeded";

  return (
    <div className="space-y-5" data-testid="voice-panel">
      <div>
        <Line label="Chave cadastrada" value={yesNo(voice.credentialConfigured)} />
        <Line label="Leitura de áudio" value={voice.featureFlagEnabled ? "Ligada" : "Desligada"} />
        <Line label="Funcionou de verdade" value={proven ? "Sim" : "Ainda não"} />
        <Line label="Teste de áudio" value={CANARY_LABEL[voice.canaryState] ?? "Não consultado"} />
        <Line label="Último áudio" value={formatWhen(voice.lastOutcomeAt)} />
        <Line
          label="Tamanho máximo do áudio"
          value={`${Math.round(voice.maxBytes / 1024 / 1024)} MB`}
        />
      </div>
      <Alert className="rounded-2xl eva-tone-warning">
        <ShieldCheck className="size-4" aria-hidden="true" />
        <AlertTitle>Teste com um áudio por vez</AlertTitle>
        <AlertDescription>
          Ligar a leitura não envia nada ao cliente. Cada áudio de teste e cada resposta de teste
          precisam ser liberados um a um.
        </AlertDescription>
      </Alert>
      <div className="flex flex-col gap-2 sm:flex-row sm:flex-wrap">
        {voice.featureFlagEnabled ? (
          <>
            <Button
              variant="outline"
              className="min-h-11"
              disabled={nextAudio.isPending}
              onClick={() => nextAudio.mutate(undefined, { onSuccess: onChanged })}
            >
              <AudioLines aria-hidden="true" />
              {nextAudio.isPending ? "Liberando…" : "Liberar o próximo áudio de teste"}
            </Button>
            <Button
              variant="outline"
              className="min-h-11"
              disabled={oneReply.isPending}
              onClick={() => oneReply.mutate(undefined, { onSuccess: onChanged })}
            >
              {oneReply.isPending ? "Liberando…" : "Liberar 1 resposta de teste"}
            </Button>
          </>
        ) : (
          <p className="text-sm text-muted-foreground">
            A leitura de áudio está desligada. Ela é ligada pela equipe técnica.
          </p>
        )}
      </div>
      {nextAudio.isSuccess ? (
        <p role="status" className="text-sm">
          Pronto. Envie um áudio pelo número de teste aprovado. Só uma mensagem será lida e nada
          será respondido ao cliente.
        </p>
      ) : null}
      {nextAudio.isError ? (
        <p role="alert" className="text-sm text-destructive">
          {describeError(nextAudio.error, "Não foi possível liberar o áudio.")}
        </p>
      ) : null}
      {oneReply.isSuccess ? (
        <p role="status" className="text-sm">
          Uma resposta de teste liberada. Vale por 15 minutos e só para a conversa de teste.
        </p>
      ) : null}
      {oneReply.isError ? (
        <p role="alert" className="text-sm text-destructive">
          {describeError(oneReply.error, "Não foi possível liberar a resposta.")}
        </p>
      ) : null}

      <VoiceEconomyPanel empresaId={empresaId} />
    </div>
  );
}

// ---------------------------------------------------------------- Base de Leads

const CNPJ_MODE_LABEL: Record<TrustedPublicDataConfig["mode"], string> = {
  LIVE_READ: "Consultando a Receita ao vivo",
  CACHE_ONLY: "Só usando o que já foi guardado",
  DISABLED: "Desligada",
  FIXTURE_ONLY: "Modo de teste",
};

function SourceCard({
  title,
  description,
  badge,
  children,
}: {
  title: string;
  description: string;
  badge: { label: string; tone: "success" | "warning" | "neutral" | "danger" };
  children: React.ReactNode;
}) {
  return (
    <GlassCard className="space-y-4 p-5" as="article">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="text-base font-semibold">{title}</h3>
          <p className="mt-1 text-sm text-muted-foreground">{description}</p>
        </div>
        <StatusBadge tone={badge.tone}>{badge.label}</StatusBadge>
      </div>
      {children}
    </GlassCard>
  );
}

function ReceitaFonte({ empresaId }: { empresaId: string }) {
  const configuration = useTrustedPublicDataConfiguration(empresaId);
  const config = configuration.data?.config;
  const [mode, setMode] = useState<TrustedPublicDataConfig["mode"]>("LIVE_READ");
  const [stale, setStale] = useState(true);
  useEffect(() => {
    if (!config) return;
    setMode(config.mode);
    setStale(config.stale_cache_allowed);
  }, [config]);

  const badge = !config
    ? { label: "Não verificado", tone: "neutral" as const }
    : config.mode === "DISABLED"
      ? { label: "Desligada", tone: "warning" as const }
      : config.mode === "LIVE_READ"
        ? { label: "Ligada", tone: "success" as const }
        : { label: CNPJ_MODE_LABEL[config.mode], tone: "neutral" as const };

  return (
    <SourceCard
      title="Receita Federal (CNPJ)"
      description="Dados da empresa pelo CNPJ: nome, endereço e situação."
      badge={badge}
    >
      {configuration.isError ? (
        <p role="alert" className="text-sm text-destructive">
          Não foi possível ler esta fonte agora.
        </p>
      ) : (
        <>
          <div>
            <Line label="Estado" value={config ? CNPJ_MODE_LABEL[config.mode] : "Lendo…"} />
            <Line label="Registros guardados" value="Sem contagem aqui" />
            <Line label="Última alteração dos ajustes" value={formatWhen(config?.updated_at)} />
          </div>
          <div className="grid gap-3 sm:grid-cols-2">
            <div className="space-y-2">
              <Label>Como consultar</Label>
              <Select value={mode} onValueChange={(value) => setMode(value as typeof mode)}>
                <SelectTrigger aria-label="Como consultar a Receita">
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {(Object.keys(CNPJ_MODE_LABEL) as Array<keyof typeof CNPJ_MODE_LABEL>).map(
                    (key) => (
                      <SelectItem key={key} value={key}>
                        {CNPJ_MODE_LABEL[key]}
                      </SelectItem>
                    ),
                  )}
                </SelectContent>
              </Select>
            </div>
            <div className="flex items-center justify-between gap-3 rounded-xl border border-border/70 p-3">
              <span className="text-sm">Aceitar dados guardados mais antigos</span>
              <Switch
                checked={stale}
                onCheckedChange={setStale}
                aria-label="Aceitar dados guardados mais antigos"
              />
            </div>
          </div>
          <Button
            className="min-h-11"
            disabled={!config || configuration.update.isPending}
            onClick={() =>
              config && configuration.update.mutate({ ...config, mode, stale_cache_allowed: stale })
            }
          >
            {configuration.update.isPending ? "Salvando…" : "Salvar ajustes"}
          </Button>
          {configuration.update.isSuccess ? (
            <p role="status" className="text-xs text-success">
              Ajustes salvos.
            </p>
          ) : null}
          {configuration.update.error ? (
            <p role="alert" className="text-xs text-destructive">
              {describeError(configuration.update.error, "Não foi possível salvar.")}
            </p>
          ) : null}
        </>
      )}
    </SourceCard>
  );
}

function IfoodFonte() {
  return (
    <SourceCard
      title="iFood"
      description="Restaurantes e lojas por cidade."
      badge={{ label: "Sem coleta automática", tone: "warning" }}
    >
      <div>
        <Line label="Estado" value="Só a base já importada" />
        <Line label="Registros" value="Veja na base de leads" />
        <Line label="Última coleta" value="Nenhuma" />
      </div>
      <Button asChild variant="outline" className="min-h-11">
        <Link to="/crm/lead-vault">
          Abrir a base importada
          <ExternalLink aria-hidden="true" />
        </Link>
      </Button>
    </SourceCard>
  );
}

function AiqfomeFonte({ query }: { query: UseQueryResult<AiqfomeSnapshot> }) {
  const data = query.data;
  const released = Boolean(data?.catalogIngestEnabled || data?.enrichmentIngestEnabled);
  const badge = !data
    ? { label: query.isError ? "Não verificado" : "Lendo…", tone: "neutral" as const }
    : released
      ? { label: "Ligada", tone: "success" as const }
      : { label: "Bloqueada", tone: "warning" as const };
  return (
    <SourceCard
      title="Aiqfome"
      description="Estabelecimentos e cardápios por cidade."
      badge={badge}
    >
      {query.isError ? (
        <p role="alert" className="text-sm text-destructive">
          {query.error.message}
        </p>
      ) : data ? (
        <>
          <div>
            <Line
              label="Receber catálogo"
              value={data.catalogIngestEnabled ? "Liberado" : "Bloqueado"}
            />
            <Line
              label="Completar dados dos estabelecimentos"
              value={data.enrichmentIngestEnabled ? "Liberado" : "Bloqueado"}
            />
            <Line label="Cidades" value={String(data.cities)} />
            <Line label="Estabelecimentos" value={String(data.stores)} />
            <Line label="Última coleta" value={formatWhen(data.lastRun?.finishedAt)} />
          </div>
          <p className="text-xs text-muted-foreground">
            Liberar ou bloquear a recepção e escolher as cidades é feito pela equipe técnica.
          </p>
        </>
      ) : (
        <p className="text-sm text-muted-foreground">Lendo…</p>
      )}
      <Button
        variant="outline"
        className="min-h-11"
        disabled={query.isFetching}
        onClick={() => void query.refetch()}
      >
        <RefreshCw className={query.isFetching ? "animate-spin" : undefined} aria-hidden="true" />
        Atualizar
      </Button>
    </SourceCard>
  );
}

export function LeadBasePanel({
  empresaId,
  aiqfome,
}: {
  empresaId: string;
  aiqfome: UseQueryResult<AiqfomeSnapshot>;
}) {
  return (
    <div className="space-y-4" data-testid="lead-base-panel">
      <div className="grid gap-4 xl:grid-cols-3">
        <ReceitaFonte empresaId={empresaId} />
        <IfoodFonte />
        <AiqfomeFonte query={aiqfome} />
      </div>
      <LeadBaseValidationPanel empresaId={empresaId} />
      <LeadBaseAffinityPanel empresaId={empresaId} />
      <LeadBaseSegmentsPanel empresaId={empresaId} />
    </div>
  );
}
