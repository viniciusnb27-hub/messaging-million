import type { ReactNode } from "react";
import { ArrowLeft, ExternalLink, PlugZap } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import { SalvyChipPlanPanel } from "@/components/eva/SalvyChipPlanPanel";
import { WhatsAppOfficialCard } from "@/components/eva/WhatsAppOfficialCard";
import { Button } from "@/components/ui/button";
import AdsIntegrationsV11Page from "@/pages/v11/AdsIntegrationsV11Page";
import { ACQUISITION_CONNECTIONS } from "@/lib/eva/v11/acquisition";
import {
  BADGE_LABEL,
  BADGE_TONE,
  verifierId,
  type IntegrationDefinition,
  type IntegrationKey,
} from "@/lib/eva/integrations/integration-catalog";
import { formatLastEvent } from "@/lib/eva/v11/integration-connections";
import { INTEGRATION_ICON } from "./integration-icons";
import { AutomindPanel, LeadBasePanel, Line, VoicePanel } from "./IntegrationSettingsPanels";
import {
  LsxConnectionLines,
  LsxCostPanel,
  LsxFailuresPanel,
  LsxLivesPanel,
  LsxRoutinesPanel,
} from "./LsxSupplierPanels";
import { useLsxSupplierStatus, type LsxSupplierQuery } from "./use-lsx-supplier";
import { SpendLimitCard } from "./SpendLimitCard";
import { WhatsAppReplyScopesPanel } from "./WhatsAppReplyScopesPanel";
import type { IntegrationsData } from "./use-integrations-data";

function Block({
  title,
  children,
  testId,
}: {
  title: string;
  children: ReactNode;
  testId?: string;
}) {
  return (
    <GlassCard className="min-w-0 space-y-4 p-5 sm:p-6" as="section" data-testid={testId}>
      <h2 className="text-lg font-semibold">{title}</h2>
      {children}
    </GlassCard>
  );
}

const LAST_EVENT_KEY: Partial<
  Record<IntegrationKey, "asaas" | "uazapi" | "salvy" | "lsx" | "resend">
> = {
  asaas: "asaas",
  uazapi: "uazapi",
  salvy: "salvy",
  lsx: "lsx",
  resend: "resend",
};

const LAST_EVENT_LABEL: Partial<Record<IntegrationKey, string>> = {
  asaas: "Último pagamento recebido",
  uazapi: "Última mensagem recebida",
  salvy: "Último aviso da Salvy",
  lsx: "Último aviso de consulta concluída",
  resend: "Último evento de entrega",
};

/** "Sim" / "Não" / "Não verificado": nunca o valor da chave. */
function keyRegistered(item: IntegrationDefinition, data: IntegrationsData): string {
  const id = verifierId(item.verifier);
  const outcome = id ? data.checks[id] : undefined;
  if (item.verifier.kind === "ads") {
    const channelName = item.verifier.channel;
    const channel = data.ads.data?.channels.find((c) => c.channel === channelName);
    if (channel) {
      const sources = channel.lastCheck?.sources ?? {};
      const required = channel.credentials.filter((c) => c.required);
      const present = required.filter(
        (c) => c.configured || sources[c.secretName] === "vault" || sources[c.secretName] === "env",
      );
      if (required.length > 0)
        return present.length === required.length
          ? "Sim"
          : present.length === 0
            ? "Não"
            : "Só algumas";
    }
  }
  if (item.key === "elevenlabs") {
    const configured = data.readiness.data?.voice.credentialConfigured;
    return configured === undefined ? "Não verificado" : configured ? "Sim" : "Não";
  }
  if (outcome?.state === "verified") return "Sim";
  if (outcome?.state === "not_configured") return "Não";
  if (outcome?.state === "error") return "Sim, mas não confirmada";
  if (item.verifier.kind === "none") return "Sem teste disponível";
  return "Não verificado";
}

function Ajustes({
  item,
  empresaId,
  data,
  lsx,
}: {
  item: IntegrationDefinition;
  empresaId: string;
  data: IntegrationsData;
  lsx: LsxSupplierQuery;
}) {
  switch (item.key) {
    case "salvy":
      return <SalvyChipPlanPanel />;
    case "automind":
      return (
        <AutomindPanel
          empresaId={empresaId}
          overview={data.warmup.data}
          onChanged={() => void data.warmup.refetch()}
        />
      );
    case "elevenlabs":
      return (
        <div className="space-y-6">
          <VoicePanel
            empresaId={empresaId}
            voice={data.readiness.data?.voice}
            onChanged={() => void data.readiness.refetch()}
          />
          <SpendLimitCard empresaId={empresaId} integrationKey="elevenlabs" title="ElevenLabs" />
        </div>
      );
    case "uazapi":
      return <WhatsAppReplyScopesPanel empresaId={empresaId} />;
    case "whatsapp-oficial":
      return (
        <div className="space-y-4">
          <AdsIntegrationsV11Page only={["whatsapp_cloud"]} />
          <WhatsAppOfficialCard empresaId={empresaId} />
        </div>
      );
    case "meta-lead-ads":
      return <AdsIntegrationsV11Page only={["meta_ads"]} />;
    case "google-ads":
      return <AdsIntegrationsV11Page only={["google_ads"]} />;
    case "meta-pixel":
      return (
        <AdsIntegrationsV11Page
          only={["conversions"]}
          credentialFilter={(name) => name === "META_CAPI_PIXEL_ID"}
        />
      );
    case "meta-capi":
      return (
        <AdsIntegrationsV11Page
          only={["conversions"]}
          credentialFilter={(name) => name.startsWith("META_CAPI_")}
        />
      );
    case "base-de-leads":
      return <LeadBasePanel empresaId={empresaId} aiqfome={data.aiqfome} />;
    case "landing-pages":
    case "site": {
      const docs = ACQUISITION_CONNECTIONS.find(
        (connection) => connection.key === (item.key === "site" ? "site" : "landing_page"),
      );
      return (
        <div className="flex flex-col gap-2 sm:flex-row">
          <Button asChild variant="outline" className="min-h-11">
            <Link to="/crm/aquisicao">Formulários e links com origem do anúncio</Link>
          </Button>
          {docs ? (
            <Button asChild variant="ghost" className="min-h-11">
              <a href={docs.docsUrl} target="_blank" rel="noreferrer noopener">
                Como configurar
                <ExternalLink aria-hidden="true" />
              </a>
            </Button>
          ) : null}
        </div>
      );
    }
    case "lsx":
      return <LsxRoutinesPanel empresaId={empresaId} query={lsx} />;
    case "brasilnfe":
      return (
        <Button asChild variant="outline" className="min-h-11">
          <Link to="/financeiro/notas-fiscais">Abrir as notas fiscais</Link>
        </Button>
      );
    case "asaas":
      return (
        <Button asChild variant="outline" className="min-h-11">
          <Link to="/financeiro">Abrir o Financeiro</Link>
        </Button>
      );
    default:
      return <p className="text-sm text-muted-foreground">Sem ajustes por aqui.</p>;
  }
}

export function IntegrationDetail({
  item,
  empresaId,
  data,
}: {
  item: IntegrationDefinition;
  empresaId: string;
  data: IntegrationsData;
}) {
  const Icon = INTEGRATION_ICON[item.key];
  const badge = data.badges[item.key] ?? "unverified";
  const id = verifierId(item.verifier);
  const outcome = id ? data.checks[id] : undefined;
  const eventKey = LAST_EVENT_KEY[item.key];
  const lsx = useLsxSupplierStatus(item.key === "lsx" ? empresaId : null);
  const isLsx = item.key === "lsx";
  const testing = data.running !== null && (data.running === id || data.running === "all");

  return (
    <div className="min-w-0 space-y-6 pb-10" data-testid={`integration-detail-${item.key}`}>
      <div className="space-y-4">
        <Button asChild variant="ghost" size="sm" className="-ml-2 min-h-11">
          <Link to="/integracoes">
            <ArrowLeft aria-hidden="true" />
            Integrações
          </Link>
        </Button>
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="flex min-w-0 items-start gap-3">
            <div className="grid size-12 shrink-0 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
              <Icon className="size-6" aria-hidden="true" />
            </div>
            <div className="min-w-0">
              <h1 className="text-2xl font-semibold">{item.name}</h1>
              <p className="mt-1 text-sm text-muted-foreground">{item.purpose}</p>
            </div>
          </div>
          <StatusBadge tone={BADGE_TONE[badge]}>{BADGE_LABEL[badge]}</StatusBadge>
        </div>
      </div>

      <Block title="Conexão" testId="integration-connection">
        <div>
          <Line label="Estado" value={BADGE_LABEL[badge]} />
          <Line label="Chave cadastrada" value={keyRegistered(item, data)} />
          {eventKey ? (
            <Line
              label={LAST_EVENT_LABEL[item.key] ?? "Último evento"}
              value={formatLastEvent(data.lastEvents.data?.events?.[eventKey])}
            />
          ) : null}
          {isLsx ? <LsxConnectionLines query={lsx} /> : null}
        </div>
        {outcome?.message ? (
          <p
            role="status"
            className={`rounded-2xl border p-3 text-sm ${outcome.state === "verified" ? "eva-tone-success" : "eva-tone-warning"}`}
          >
            {outcome.message}
          </p>
        ) : null}
        {item.verifier.kind !== "none" ? (
          <Button
            className="min-h-11"
            onClick={() => void data.verifyOne(item)}
            disabled={data.running !== null}
          >
            <PlugZap className={testing ? "animate-pulse" : undefined} aria-hidden="true" />
            {testing ? "Testando…" : "Testar conexão"}
          </Button>
        ) : (
          <p className="text-sm text-muted-foreground">
            Esta integração não tem teste de conexão. O estado vem do uso real.
          </p>
        )}
      </Block>

      <div className="grid gap-4 md:grid-cols-2">
        <Block title="Limites e custos" testId="integration-limits">
          {isLsx ? (
            <LsxCostPanel empresaId={empresaId} query={lsx} />
          ) : (
            <ul className="list-disc space-y-1.5 pl-5 text-sm text-muted-foreground">
              {item.limits.map((line) => (
                <li key={line}>{line}</li>
              ))}
            </ul>
          )}
        </Block>
        <Block title="Uso" testId="integration-usage">
          <ul className="list-disc space-y-1.5 pl-5 text-sm text-muted-foreground">
            {item.usage.map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
        </Block>
      </div>

      {isLsx ? (
        <Block title="Vidas na LSX e na Eva" testId="integration-lives">
          <LsxLivesPanel query={lsx} />
        </Block>
      ) : null}

      <Block title={isLsx ? "Rotinas" : "Ajustes"} testId="integration-settings">
        <Ajustes item={item} empresaId={empresaId} data={data} lsx={lsx} />
      </Block>

      {isLsx ? (
        <Block title="Últimas falhas" testId="integration-failures">
          <LsxFailuresPanel query={lsx} />
        </Block>
      ) : null}
    </div>
  );
}
