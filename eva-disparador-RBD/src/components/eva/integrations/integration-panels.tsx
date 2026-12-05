import { lazy, Suspense, type ReactNode } from "react";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { useChannelHealth } from "@/hooks/useSystemHealth";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { SENTRY_INTEGRATION_KEY } from "@/components/integrations/SentryStatusCard";
import { hasEvaV11Flag, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

const ApiManagerPanel = lazy(() =>
  import("./ApiManagerPanel").then((m) => ({ default: m.ApiManagerPanel })),
);

const SentryStatusCard = lazy(() =>
  import("@/components/integrations/SentryStatusCard").then((m) => ({
    default: m.SentryStatusCard,
  })),
);
const GoogleBusinessCard = lazy(() =>
  import("@/components/integrations/mobipedidos/google-business/GoogleBusinessCard").then((m) => ({
    default: m.GoogleBusinessCard,
  })),
);
const ChannelHealthCard = lazy(() =>
  import("@/components/eva/ChannelHealthSection").then((m) => ({
    default: m.ChannelHealthCard,
  })),
);

const OpenDeliveryPedidosPanel = lazy(
  () => import("@/components/integrations/mobipedidos/mobipedidos-od-pedidos"),
);
const OpenDeliveryOrderApiPanel = lazy(
  () => import("@/components/integrations/mobipedidos/mobipedidos-od-order-api"),
);
const LogisticaProvidersPanel = lazy(
  () => import("@/components/integrations/mobipedidos/mobipedidos-logistica"),
);
const IfoodReviewsPanel = lazy(
  () => import("@/components/integrations/mobipedidos/mobipedidos-ifood-reviews"),
);

/** Pedidos Open Delivery precisa da empresa selecionada. */
function PedidosOpenDeliveryPanel() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  if (runtime.isLoading) return <LoadingState label="Carregando Pedidos Open Delivery" />;
  if (!empresaId) {
    return (
      <EmptyDataState
        title="Escolha uma empresa"
        description="Selecione a empresa no topo da tela para ver os pedidos Open Delivery."
      />
    );
  }
  return <OpenDeliveryPedidosPanel empresaId={empresaId} />;
}

/** Com a empresa, o painel de avaliações liga e desliga a leitura. */
function AvaliacoesIfoodPanel() {
  const runtime = useEvaV11Runtime();
  return <IfoodReviewsPanel empresaId={runtime.data?.empresaId} />;
}

/** A RPC de saúde dos canais só atende o dono C-Level. */
function ChannelHealthPanel() {
  const runtime = useEvaV11Runtime();
  const q = useChannelHealth(runtime.data?.ownerCLevel === true);
  if (q.isError) {
    return (
      <ErrorDataState
        message="Não foi possível ler a saúde dos canais."
        onRetry={() => q.refetch()}
      />
    );
  }
  return <ChannelHealthCard data={q.data} loading={q.isLoading} />;
}

export type IntegrationGroup = "infra" | "mobipedidos";

/** Títulos dos grupos na navegação. "Pagamentos" fica na página (Asaas e Gateways). */
export const INTEGRATION_GROUP_LABEL: Record<IntegrationGroup, string> = {
  infra: "Infra e monitoramento",
  mobipedidos: "MobiPedidos",
};

export type IntegrationPanel = {
  group: IntegrationGroup;
  /** Valor de `?aba=` na URL. */
  key: string;
  label: string;
  description: string;
  flag: string;
  roles: readonly string[];
  render: () => ReactNode;
};

/**
 * Abas extras da tela de Integrações. Para acrescentar uma integração
 * (ex.: Open Delivery), basta uma entrada nesta lista.
 */
export const INTEGRATION_PANELS: readonly IntegrationPanel[] = [
  {
    group: "infra",
    key: "api",
    label: "Gestor de API",
    description: "Gere e autorize as credenciais dos parceiros da Yatta API.",
    flag: "eva.api_manager",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando credenciais" />}>
        <ApiManagerPanel />
      </Suspense>
    ),
  },
  {
    group: "infra",
    key: SENTRY_INTEGRATION_KEY,
    label: "Sentry",
    description:
      "Monitoramento de erros da EVA: mostra se está configurado e ligado, sem expor a chave.",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando Sentry" />}>
        <SentryStatusCard />
      </Suspense>
    ),
  },
  {
    group: "mobipedidos",
    key: "google-business",
    label: "Google Business",
    description:
      "Botão Pedir online, horário e feriados, e avaliações do Google nas lojas MobiPedidos.",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando Google Business" />}>
        <GoogleBusinessCard />
      </Suspense>
    ),
  },
  {
    group: "infra",
    key: "channel_health",
    label: "Saúde dos canais",
    description: "Alerta quando um canal de atendimento cai: mostra a situação de cada canal.",
    flag: "eva.integrations_center",
    roles: ["c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando saúde dos canais" />}>
        <ChannelHealthPanel />
      </Suspense>
    ),
  },
  {
    group: "mobipedidos",
    key: "mobipedidos-od-pedidos",
    label: "Pedidos Open Delivery",
    description: "Recebe pedidos de 99Food, Keeta, Aiqfome e outros apps no MobiPedidos.",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando Pedidos Open Delivery" />}>
        <PedidosOpenDeliveryPanel />
      </Suspense>
    ),
  },
  {
    group: "mobipedidos",
    key: "mobipedidos-od-order-api",
    label: "Order API para PDVs",
    description: "Os PDVs dos clientes puxam os pedidos da loja pela Open Delivery.",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando Order API" />}>
        <OpenDeliveryOrderApiPanel />
      </Suspense>
    ),
  },
  {
    group: "mobipedidos",
    key: "mobipedidos-logistica",
    label: "Entregadores parceiros",
    description: "Freemobi, Foody, Machine, Pick n Go, Mottu e Husky para as entregas das lojas.",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando entregadores parceiros" />}>
        <LogisticaProvidersPanel />
      </Suspense>
    ),
  },
  {
    group: "mobipedidos",
    key: "mobipedidos-ifood-reviews",
    label: "Avaliações iFood",
    description: "Leia e responda às avaliações do iFood das lojas.",
    flag: "eva.integrations_center",
    roles: ["admin", "c_level"],
    render: () => (
      <Suspense fallback={<LoadingState label="Carregando avaliações do iFood" />}>
        <AvaliacoesIfoodPanel />
      </Suspense>
    ),
  },
];

export function visibleIntegrationPanels(
  context: EvaV11RuntimeContext | null | undefined,
  panels: readonly IntegrationPanel[] = INTEGRATION_PANELS,
) {
  if (!context) return [];
  return panels.filter(
    (panel) =>
      hasEvaV11Flag(context, panel.flag) &&
      panel.roles.some((role) => context.roles.includes(role)),
  );
}
