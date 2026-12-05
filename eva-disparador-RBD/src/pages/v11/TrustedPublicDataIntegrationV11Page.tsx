import {
  Database,
  ExternalLink,
  RefreshCw,
  Save,
  ShieldCheck,
  SlidersHorizontal,
} from "lucide-react";
import { useEffect, useState } from "react";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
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
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useTrustedPublicDataConfiguration } from "@/lib/eva/v11/api";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { describeError } from "@/lib/eva/conversation-errors";

const capabilities = [
  ["company.cnpj.lookup", "CNPJ / Empresa", "YATTA_COFRE_CNPJ", "BrasilAPI secondary-only"],
  ["postal.cep.lookup_v2", "CEP / Endereço", "BrasilAPI", "Enriquecimento público"],
  ["calendar.holidays", "Calendário", "BrasilAPI", "Fatos de feriados"],
  ["banking.banks", "Bancos / ISPB", "BrasilAPI", "Referência financeira"],
  ["banking.pix_participants", "Participantes PIX", "BrasilAPI", "Não é prova de titularidade"],
  ["geo.ddd", "DDD / GeoContext", "BrasilAPI", "Precisão externa limitada"],
  ["economic.rates", "Taxas", "BrasilAPI", "Sem mutação financeira"],
  ["economic.fx", "Câmbio", "BrasilAPI", "Sem stale financeiro silencioso"],
] as const;

export default function TrustedPublicDataIntegrationV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const allowed =
    Boolean(context) &&
    context?.ownerCLevel === true &&
    hasEvaV11Capability(context, "integrations.read") &&
    hasEvaV11Flag(context, "eva.integrations_center");
  const configuration = useTrustedPublicDataConfiguration(allowed ? context?.empresaId : null);
  const [mode, setMode] = useState("LIVE_READ");
  const [timeoutMs, setTimeoutMs] = useState("8000");
  const [maxRetries, setMaxRetries] = useState("2");
  const [threshold, setThreshold] = useState("3");
  const [cooldown, setCooldown] = useState("30");
  const [staleAllowed, setStaleAllowed] = useState(true);
  const [killSwitchReason, setKillSwitchReason] = useState("");

  useEffect(() => {
    if (!configuration.data?.config) return;
    const config = configuration.data.config;
    setMode(config.mode);
    setTimeoutMs(String(config.timeout_ms));
    setMaxRetries(String(config.max_retries));
    setThreshold(String(config.circuit_failure_threshold));
    setCooldown(String(config.circuit_cooldown_seconds));
    setStaleAllowed(config.stale_cache_allowed);
    setKillSwitchReason(config.kill_switch_reason ?? "");
  }, [configuration.data]);

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!allowed) return <OwnerOnlyNotice />;
  if (configuration.isLoading) return <V11ReadModelLoading />;
  if (configuration.isError || !configuration.data)
    return (
      <V11ReadModelError
        message="Não foi possível carregar a configuração da BRASIL API."
        onRetry={() => void configuration.refetch()}
      />
    );
  const save = () =>
    configuration.update.mutate({
      mode: mode as "LIVE_READ" | "CACHE_ONLY" | "DISABLED" | "FIXTURE_ONLY",
      timeout_ms: Number(timeoutMs),
      max_retries: Number(maxRetries),
      circuit_failure_threshold: Number(threshold),
      circuit_cooldown_seconds: Number(cooldown),
      stale_cache_allowed: staleAllowed,
      kill_switch_reason: killSwitchReason.trim() || null,
    });

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Integrações / Dados"
        title="BRASIL API"
        description="Controle visual da integração BRASIL API na EVA. Ajustes são por empresa, auditáveis e não expõem credenciais."
        meta={[
          { label: "Estado", value: "Implementada sem prova live", tone: "warning" },
          { label: "Efeitos", value: "Leitura protegida", tone: "info" },
        ]}
        actions={
          <Button
            variant="outline"
            onClick={() => void configuration.refetch()}
            disabled={configuration.isFetching}
          >
            <RefreshCw className={configuration.isFetching ? "animate-spin" : undefined} />{" "}
            Atualizar
          </Button>
        }
      />
      <Alert className="rounded-2xl border-success/30 bg-success/5">
        <ShieldCheck className="size-4" />
        <AlertTitle>Contrato governado; operação live não comprovada</AlertTitle>
        <AlertDescription>
          A tela configura o provedor, mas não comprova consulta, freshness, persistência ou consumo
          pela EVA. Nenhum ajuste ativa envio, pagamento, crawler ou migração remota.
        </AlertDescription>
      </Alert>
      <div className="grid gap-5 xl:grid-cols-[minmax(0,1.5fr)_minmax(22rem,0.8fr)]">
        <GlassCard className="p-6">
          <div className="flex items-start justify-between gap-4">
            <div className="flex items-start gap-3">
              <div className="grid size-11 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
                <Database className="size-5" />
              </div>
              <div>
                <h2 className="text-xl font-semibold">Capabilities conectadas</h2>
                <p className="mt-1 text-sm text-muted-foreground">
                  Fonte, autoridade e limite de uso por capability.
                </p>
              </div>
            </div>
            <StatusBadge tone="info">8 capabilities modeladas</StatusBadge>
          </div>
          <div className="mt-6 divide-y divide-border/60">
            {capabilities.map(([id, label, authority, note]) => (
              <div className="flex flex-wrap items-center justify-between gap-3 py-3" key={id}>
                <div>
                  <p className="font-medium">{label}</p>
                  <p className="text-xs text-muted-foreground">
                    {id} · {note}
                  </p>
                </div>
                <div className="flex items-center gap-2">
                  <StatusBadge tone="info">{authority}</StatusBadge>
                  <StatusBadge tone="warning">Proveniência sem recibo live</StatusBadge>
                </div>
              </div>
            ))}
          </div>
        </GlassCard>
        <GlassCard className="p-6">
          <div className="flex items-center gap-2">
            <SlidersHorizontal className="size-4 text-primary" />
            <h2 className="font-semibold">Ajustes editáveis</h2>
          </div>
          <p className="mt-1 text-xs leading-5 text-muted-foreground">
            A configuração é salva no boundary privado por empresa. O modo LIVE_READ continua
            limitado a dados públicos read-only.
          </p>
          <div className="mt-5 space-y-4">
            <div className="space-y-2">
              <Label>Modo do provedor</Label>
              <Select value={mode} onValueChange={setMode}>
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="LIVE_READ">LIVE_READ</SelectItem>
                  <SelectItem value="CACHE_ONLY">CACHE_ONLY</SelectItem>
                  <SelectItem value="DISABLED">DISABLED</SelectItem>
                  <SelectItem value="FIXTURE_ONLY">FIXTURE_ONLY</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="grid grid-cols-2 gap-3">
              <div className="space-y-2">
                <Label>Tempo limite (ms)</Label>
                <Input
                  aria-label="Tempo limite em milissegundos"
                  value={timeoutMs}
                  onChange={(e) => setTimeoutMs(e.target.value)}
                  inputMode="numeric"
                />
              </div>
              <div className="space-y-2">
                <Label>Máximo de tentativas</Label>
                <Input
                  aria-label="Máximo de tentativas"
                  value={maxRetries}
                  onChange={(e) => setMaxRetries(e.target.value)}
                  inputMode="numeric"
                />
              </div>
              <div className="space-y-2">
                <Label>Falhas até pausar a fonte</Label>
                <Input
                  aria-label="Falhas até pausar a fonte"
                  value={threshold}
                  onChange={(e) => setThreshold(e.target.value)}
                  inputMode="numeric"
                />
              </div>
              <div className="space-y-2">
                <Label>Pausa após falhas (segundos)</Label>
                <Input
                  aria-label="Pausa após falhas, em segundos"
                  value={cooldown}
                  onChange={(e) => setCooldown(e.target.value)}
                  inputMode="numeric"
                />
              </div>
            </div>
            <div className="flex items-center justify-between rounded-xl border border-border/70 p-3">
              <div>
                <p className="text-sm font-medium">Permitir dados em cache antigos</p>
                <p className="text-xs text-muted-foreground">
                  Bloqueado para decisão financeira sensível.
                </p>
              </div>
              <Switch
                checked={staleAllowed}
                onCheckedChange={setStaleAllowed}
                aria-label="Permitir dados em cache antigos"
              />
            </div>
            <div className="space-y-2">
              <Label>Motivo do desligamento</Label>
              <Input
                value={killSwitchReason}
                onChange={(event) => setKillSwitchReason(event.target.value)}
                placeholder="Ex.: provedor em manutenção ou schema drift"
                aria-label="Motivo do desligamento"
                maxLength={500}
              />
            </div>
            <Button className="w-full" onClick={save} disabled={configuration.update.isPending}>
              <Save className="size-4" />{" "}
              {configuration.update.isPending ? "Salvando…" : "Salvar ajustes"}
            </Button>
            {configuration.update.isSuccess ? (
              <p className="text-xs text-success">Ajustes salvos com sucesso.</p>
            ) : null}
            {configuration.update.error ? (
              <p className="text-xs text-destructive">
                {describeError(configuration.update.error, "Falha ao salvar.")}
              </p>
            ) : null}
          </div>
        </GlassCard>
      </div>
      <GlassCard className="p-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h2 className="font-semibold">CNPJ: autoridade protegida</h2>
            <p className="mt-1 text-sm text-muted-foreground">
              YATTA_COFRE_CNPJ é a única autoridade primária. BrasilAPI aparece apenas como fonte
              secundária governada.
            </p>
          </div>
          <StatusBadge tone="success">NO_SECOND_CNPJ_AUTHORITY</StatusBadge>
        </div>
        <div className="mt-4 flex flex-wrap gap-2 text-xs text-muted-foreground">
          <span className="rounded-full border border-border px-3 py-1">Evidence registry</span>
          <span className="rounded-full border border-border px-3 py-1">
            Field conflict resolver
          </span>
          <span className="rounded-full border border-border px-3 py-1">MCP only</span>
          <span className="rounded-full border border-border px-3 py-1">
            Nenhuma chamada do navegador ao provedor
          </span>
        </div>
      </GlassCard>
      <div className="flex items-center gap-2 text-xs text-muted-foreground">
        <ExternalLink className="size-3.5" /> Configurações externas, credenciais e testes reais
        permanecem gates separados.
      </div>
    </div>
  );
}
