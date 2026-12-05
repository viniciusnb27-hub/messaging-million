import { Link, useSearchParams } from "react-router-dom";
import { OwnerOnlyNotice } from "@/components/eva/OwnerOnlyNotice";
import { PageHeader, StatusBadge } from "@/components/eva";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { IntegrationDetail } from "@/components/integrations/IntegrationDetail";
import { AiSpendLimitsSection } from "@/components/integrations/SpendLimitCard";
import { InfraBillingPanel } from "@/components/integrations/InfraBillingPanel";
import { IntegrationsGrid, VerifyAllBar } from "@/components/integrations/IntegrationsGrid";
import { useIntegrationsData } from "@/components/integrations/use-integrations-data";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  BADGE_LABEL,
  BADGE_TONE,
  INTEGRATIONS,
  integrationByKey,
  type IntegrationBadge,
} from "@/lib/eva/integrations/integration-catalog";
import {
  INTEGRATION_GROUP_LABEL,
  visibleIntegrationPanels,
  type IntegrationGroup,
  type IntegrationPanel,
} from "@/components/eva/integrations/integration-panels";
import { cn } from "@/lib/utils";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";

const pill = (current: boolean) =>
  cn(
    "inline-flex min-h-11 items-center rounded-full border px-4 text-sm font-medium transition",
    current
      ? "border-primary bg-primary/10 text-primary"
      : "border-border text-muted-foreground hover:text-foreground",
  );

/** Navegação por tipo: serviços, infra/monitoramento, MobiPedidos e pagamentos. */
function IntegrationsNav({
  panels,
  activeKey,
  showGateways,
}: {
  panels: readonly IntegrationPanel[];
  activeKey: string;
  showGateways: boolean;
}) {
  const groups = (Object.keys(INTEGRATION_GROUP_LABEL) as IntegrationGroup[])
    .map((group) => ({
      title: INTEGRATION_GROUP_LABEL[group],
      panels: panels.filter((panel) => panel.group === group),
    }))
    .filter((group) => group.panels.length > 0);
  if (groups.length === 0 && !showGateways) return null;
  return (
    <nav aria-label="Seções de integrações" className="space-y-3">
      <div className="flex flex-wrap items-center gap-2">
        <Link
          to="/integracoes"
          aria-current={activeKey === "" ? "page" : undefined}
          data-testid="integrations-tab-servicos"
          className={pill(activeKey === "")}
        >
          Todos os serviços
        </Link>
      </div>
      {groups.map((group) => (
        <div key={group.title} className="flex flex-wrap items-center gap-2">
          <span className="w-full text-xs font-semibold uppercase tracking-wide text-muted-foreground sm:w-40">
            {group.title}
          </span>
          {group.panels.map((panel) => (
            <Link
              key={panel.key}
              to={`/integracoes?aba=${panel.key}`}
              aria-current={activeKey === panel.key ? "page" : undefined}
              data-testid={`integrations-tab-${panel.key}`}
              className={pill(activeKey === panel.key)}
            >
              {panel.label}
            </Link>
          ))}
        </div>
      ))}
      {showGateways ? (
        <div className="flex flex-wrap items-center gap-2">
          <span className="w-full text-xs font-semibold uppercase tracking-wide text-muted-foreground sm:w-40">
            Pagamentos
          </span>
          <Link to="/integracoes/gateways" className={pill(false)}>
            Gateways por empresa
          </Link>
        </div>
      ) : null}
    </nav>
  );
}

const SUMMARY_ORDER: readonly IntegrationBadge[] = ["error", "off", "unverified", "working"];

/** Resumo clicável: cada estado filtra a lista; os que têm erro aparecem pelo nome. */
function StatusSummary({
  counts,
  badges,
  selected,
  note,
}: {
  counts: Record<IntegrationBadge, number> & { total: number };
  badges: Readonly<Record<string, IntegrationBadge>>;
  selected: IntegrationBadge | null;
  note: string | null;
}) {
  const withError = INTEGRATIONS.filter((item) => badges?.[item.key] === "error");
  return (
    <div className="space-y-2" data-testid="integrations-summary">
      <div className="flex flex-wrap items-center gap-2">
        {SUMMARY_ORDER.filter((badge) => (counts?.[badge] ?? 0) > 0).map((badge) => (
          <Link
            key={badge}
            to={selected === badge ? "/integracoes" : `/integracoes?estado=${badge}`}
            aria-current={selected === badge ? "true" : undefined}
            className="min-h-11 rounded-full focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring inline-flex items-center"
          >
            <StatusBadge tone={BADGE_TONE[badge]}>
              {counts?.[badge] ?? 0} {BADGE_LABEL[badge].toLowerCase()}
            </StatusBadge>
          </Link>
        ))}
        {selected ? (
          <Link
            to="/integracoes"
            className="text-sm text-primary underline-offset-4 hover:underline"
          >
            Mostrar todas
          </Link>
        ) : null}
      </div>
      {withError.length > 0 ? (
        <p className="text-sm text-muted-foreground">
          Com erro:{" "}
          {withError.map((item, index) => (
            <span key={item.key}>
              {index > 0 ? ", " : ""}
              <Link
                to={`/integracoes?i=${item.key}`}
                className="font-medium text-destructive underline-offset-4 hover:underline"
              >
                {item.name}
              </Link>
            </span>
          ))}
        </p>
      ) : null}
      {note ? <p className="text-sm text-muted-foreground">{note}</p> : null}
    </div>
  );
}

/**
 * Integrações: uma grade de cartões (um por fornecedor) com selo e um único botão
 * "Verificar tudo". Cada cartão abre /integracoes?i=<chave> com Conexão, Limites e
 * custos, Uso e os ajustes daquele fornecedor. Nenhum segredo chega à tela.
 */
export default function AdminIntegrationsV11Page() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const allowed =
    Boolean(context) &&
    context?.ownerCLevel === true &&
    hasEvaV11Capability(context, "integrations.read") &&
    hasEvaV11Flag(context, "eva.integrations_center");
  const empresaId = allowed ? (context?.empresaId ?? null) : null;
  const data = useIntegrationsData(empresaId);
  const [params] = useSearchParams();
  const selected = integrationByKey(params.get("i"));
  const estadoParam = params.get("estado");
  const estado: IntegrationBadge | null =
    estadoParam === "error" ||
    estadoParam === "off" ||
    estadoParam === "unverified" ||
    estadoParam === "working"
      ? estadoParam
      : null;

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!allowed || !empresaId) return <OwnerOnlyNotice />;

  const panels = visibleIntegrationPanels(context);
  const activePanel = panels.find((panel) => panel.key === params.get("aba")) ?? null;

  if (selected) return <IntegrationDetail item={selected} empresaId={empresaId} data={data} />;

  return (
    <div className="min-w-0 space-y-6 pb-8" data-testid="integrations-page">
      <PageHeader
        eyebrow="Sistema EVA"
        title="Integrações"
        description="Cada integração mostra um estado só: desligada, ligada mas faltando algo, ou funcionando. Toque em uma para ver a conexão e os ajustes."
        actions={
          <VerifyAllBar
            running={data.running !== null}
            summary={null}
            onVerify={() => void data.verifyEverything()}
          />
        }
      />
      <IntegrationsNav
        panels={panels}
        activeKey={activePanel?.key ?? ""}
        showGateways={hasEvaV11Flag(context, "eva.gateway_por_empresa")}
      />
      {activePanel ? null : (
        <StatusSummary
          counts={data.counts}
          badges={data.badges}
          selected={estado}
          note={
            data.summary
              ?.split(" · ")
              .filter((part) => /pulada|testada/.test(part))
              .join(" · ") || null
          }
        />
      )}
      {activePanel ? (
        <section
          aria-label={activePanel.label}
          data-testid={`integrations-panel-${activePanel.key}`}
        >
          <p className="mb-3 text-sm text-muted-foreground">{activePanel.description}</p>
          {activePanel.render()}
        </section>
      ) : (
        <>
          <IntegrationsGrid badges={data.badges} only={estado} />
          <AiSpendLimitsSection empresaId={empresaId} />
          <InfraBillingPanel empresaId={empresaId} />
        </>
      )}
    </div>
  );
}
