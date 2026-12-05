import { lazy, type ReactNode } from "react";
import { Navigate, useParams } from "react-router-dom";
import { FranquiaTelaUnificada } from "@/components/eva/FranquiaTelaUnificada";
import {
  FinanceOperationApprovalsPage,
  FinanceOperationContractsPage,
  FinanceOperationPayablesPage,
  FinanceOperationReceivablesPage,
  FinanceControlV11Page,
  FinanceCashV11Page,
  FinanceBudgetV11Page,
  FinanceDebtsV11Page,
  FinanceManagementV11Page,
  FinanceBalancesV11Page,
  FinancePeopleV11Page,
  FinanceUnitsV11Page,
  FinancialIntelligenceOperatingSystemV11Page,
  FinanceCentersV11Page,
  DreV11Page,
  NfseV11Page,
  ExecutiveBiV11Page,
  FranchiseFinanceV11Page,
  SellerHomeV11Page,
  EquipeRevendasV11Page,
  GoalsV11Page,
  FranchiseHomeV11Page,
  FranquiaRevendaV11Page,
  FranquiaUnidadeV11Page,
  ConversationQualityV11Page,
  DiretoriaHistoricoAcoesV11Page,
  FranchiseBiV11Page,
  FranchiseManagementSummaryV11Page,
  RevendaManagementV11Page,
  AcademyNativeV11Page,
  AgentFactoryV11Page,
  ClinicAdminWorkspaceV11Page,
  ClinicaGestaoV11Page,
  MobiPedidosGestaoV11Page,
  Customer360V11Page,
  CustomersCockpitV11Page,
  ProductOperatingSystemV11Page,
  MobiMedicalPlansV11Page,
  ProductInstancesV11Page,
  FinanceMonthCloseControlV11Page,
  IntercompanyControlV11Page,
  RolloutGovernanceV11Page,
  SecurityControlV11Page,
  McpControlPlaneV11Page,
  WorkflowStudioV11Page,
  TrustedPublicDataIntegrationV11Page,
  AdminIntegrationsV11Page,
  AccountingBridgeV11Page,
  AcquisitionV11Page,
  BillingOperationsV11Page,
  CardsAdvancesV11Page,
  CollectionsV11Page,
  ContractsObligationsV11Page,
  CostAllocationsV11Page,
  CrmConfigurationV11Page,
  DataGovernanceV11Page,
  ExpensesReimbursementsV11Page,
  FinanceAssetsV11Page,
  FinanceDocumentsV11Page,
  HandoffRecoveryV11Page,
  HrWorkspaceV11Page,
  NotionIntegrationV11Page,
  PartnerChannelWorkspaceV11Page,
  PeopleHubV11Page,
  PortfolioProjectsV11Page,
  PostSaleWorkspaceV11Page,
  ProposalsV11Page,
  ProviderReadinessV11Page,
  StrategyWorkspaceV11Page,
  SuppliersV11Page,
  SupportWorkspaceV11Page,
  TendersWorkspaceV11Page,
  TreasuryControlsV11Page,
  WorkActionCenterV11Page,
  GovernanceWorkspaceV11Page,
  OperationsControlTowerV11Page,
  OrchestraV11Page,
  EvaLiveMapV11Page,
  SystemHealthV11Page,
  FluxosV11Page,
  DesignSystemV11Page,
  CockpitV11Page,
  CompanyCLevelSpacePage,
  CompanyDataV11Page,
  EvaSystemCLevelSpacePage,
  CompanyDocsV11Page,
  EvaManualV11Page,
  BussolaV11Page,
  BlacklistEvaV11Page,
  AjustesHubV11Page,
} from "@/lib/eva/v11/planned-route-pages";
import {
  ClinicaConsultationsRoute,
  ClinicaGestaoShell,
  ClinicaLsxRoute,
  ClinicaPatientsRoute,
  ClinicaPendenciesRoute,
  ClinicaSettingsRoute,
} from "@/components/eva/clinica-gestao/Shell";
import { ClinicaFlagRoute } from "@/components/eva/clinica-gestao/ClinicaFlagRoute";
import {
  MobiPedidosGestaoShell,
  MobiPedidosHealthRoute,
  MobiPedidosOnboardingRoute,
  MobiPedidosPendenciesRoute,
  MobiPedidosStoreDetailRoute,
  MobiPedidosStoresRoute,
  MobiPedidosSubscriptionsRoute,
} from "@/components/eva/mobipedidos-gestao/Shell";
import { V11ModuleScaffold } from "@/components/eva/V11ModuleScaffold";
import { getHiddenWorkspaceRedirect } from "@/lib/eva/v11/hidden-workspaces";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";
import { FinanceWorkspaceRouteGuard } from "@/components/eva/FinanceWorkspaceRouteGuard";
import { RoleAwareFinancePeopleRoute } from "@/components/eva/RoleAwareFinancePeopleRoute";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";
import { CrmWorkspaceShell } from "@/components/eva/CrmWorkspaceShell";
import { FranchiseWorkspaceShell } from "@/components/eva/FranchiseWorkspaceShell";
import { ManagementWorkspaceShell } from "@/components/eva/ManagementWorkspaceShell";
import { ProductsWorkspaceShell } from "@/components/eva/ProductsWorkspaceShell";
import { SystemWorkspaceShell } from "@/components/eva/SystemWorkspaceShell";
import { V11ModuleRouteGuard } from "@/components/eva/V11ModuleRouteGuard";
import { VenderWorkspaceShell } from "@/components/eva/vender/VenderWorkspaceShell";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useOpenLeads } from "@/lib/eva/vender/open-leads";
import {
  VenderFlagRedirect,
  useVenderModeActive,
} from "@/components/eva/vender/VenderFlagRedirect";
import { VENDER_ROUTES } from "@/lib/eva/vender/contract";
import type { FinanceWorkspaceRouteKey } from "@/lib/eva/v11/finance-workspace";

const VenderHojePage = lazy(() => import("@/pages/v11/VenderHojeV11Page"));
const VenderLeadPage = lazy(() => import("@/pages/v11/VenderLeadV11Page"));
const VenderVendasPage = lazy(() => import("@/pages/v11/VenderVendasV11Page"));
const VenderClientesPage = lazy(() => import("@/pages/v11/VenderClientesV11Page"));
const VenderCampoPage = lazy(() => import("@/pages/v11/VenderCampoV11Page"));

const implemented = new Map([
  ["vender.home", <VenderHojePage />],
  ["vender.lead", <VenderLeadPage />],
  ["vender.sales", <VenderVendasPage />],
  ["vender.customers", <VenderClientesPage />],
  ["vender.field", <VenderCampoPage />],
  ["integrations.api", <Navigate to="/integracoes?aba=api" replace key="integrations.api" />],
  ["seller.home", <SellerHomeV11Page />],
  // The executive home lives at /dashboard only. /gestao is the company
  // workspace entry and opens "Empresa" so the cockpit is not served twice.
  ["management.home", <Navigate to="/empresa" replace />],
  ["commercial.conversation_quality", <ConversationQualityV11Page />],
  ["management.action_history", <DiretoriaHistoricoAcoesV11Page />],
  ["management.team", <EquipeRevendasV11Page />],
  ["management.hr", <HrWorkspaceV11Page />],
  ["management.goals", <GoalsV11Page />],
  ["management.franchises", <FranchiseManagementSummaryV11Page />],
  ["management.revendas", <RevendaManagementV11Page />],
  ["management.bi", <ExecutiveBiV11Page />],
  ["finance.management", <FinanceManagementV11Page />],
  [
    "finance.people",
    <RoleAwareFinancePeopleRoute>
      <FinancePeopleV11Page />
    </RoleAwareFinancePeopleRoute>,
  ],
  ["finance.control", <FinanceControlV11Page />],
  ["finance.cash", <FinanceCashV11Page />],
  ["finance.budget", <FinanceBudgetV11Page />],
  ["finance.planning", <FinancialIntelligenceOperatingSystemV11Page />],
  ["finance.debts", <FinanceDebtsV11Page />],
  ["finance.dre", <DreV11Page />],
  ["finance.nfse", <NfseV11Page />],
  ["finance.centers", <FinanceCentersV11Page />],
  ["finance.units", <FinanceUnitsV11Page />],
  ["franchise.home", <FranchiseHomeV11Page />],
  ["franchise.unit", <FranquiaUnidadeV11Page />],
  ["franchise.leads", <FranquiaRevendaV11Page tab="leads" />],
  [
    "franchise.customers",
    <FranquiaTelaUnificada para="/crm/clientes">
      <FranquiaRevendaV11Page tab="customers" />
    </FranquiaTelaUnificada>,
  ],
  ["franchise.team", <FranquiaRevendaV11Page tab="team" />],
  ["franchise.sell", <FranquiaRevendaV11Page tab="sell" />],
  [
    "franchise.commission",
    <FranquiaTelaUnificada para="/franquia/financeiro">
      <FranquiaRevendaV11Page tab="commission" />
    </FranquiaTelaUnificada>,
  ],
  ["franchise.finance", <FranchiseFinanceV11Page />],
  ["franchise.bi", <FranchiseBiV11Page />],
  ["legal.tenders", <TendersWorkspaceV11Page />],
  ["admin.integrations", <Navigate to="/integracoes" replace />],
  ["automation.orchestra", <OrchestraV11Page />],
]);

const guardedFinanceKeys = new Set<FinanceWorkspaceRouteKey>([
  "finance.management",
  "finance.balance",
  "finance.people",
  "finance.control",
  "finance.dre",
  "finance.nfse",
  "finance.centers",
  "finance.units",
  "finance.debts",
  "finance.cash",
  "finance.budget",
  "finance.planning",
]);

const managementModuleKeys = new Set([
  "management.home",
  "management.action_history",
  "management.team",
  "management.hr",
  "management.goals",
  "management.franchises",
  "management.revendas",
  // management.bi fica sem o menu da Empresa: o BI executivo é da Visão geral (26/10).
]);
const franchiseModuleKeys = new Set([
  "franchise.home",
  "franchise.leads",
  "franchise.customers",
  "franchise.team",
  "franchise.sell",
  "franchise.commission",
  "franchise.finance",
  "franchise.bi",
]);

function financeWorkspaceElement(routeKey: FinanceWorkspaceRouteKey, element: ReactNode) {
  return (
    <FinanceWorkspaceShell>
      <FinanceWorkspaceRouteGuard routeKey={routeKey}>{element}</FinanceWorkspaceRouteGuard>
    </FinanceWorkspaceShell>
  );
}
function financeShell(element: ReactNode) {
  return <FinanceWorkspaceShell>{element}</FinanceWorkspaceShell>;
}
function crmShell(element: ReactNode) {
  return <CrmWorkspaceShell>{element}</CrmWorkspaceShell>;
}
function managementShell(element: ReactNode) {
  return <ManagementWorkspaceShell>{element}</ManagementWorkspaceShell>;
}
function systemShell(element: ReactNode) {
  return <SystemWorkspaceShell>{element}</SystemWorkspaceShell>;
}
function productsShell(element: ReactNode) {
  return <ProductsWorkspaceShell>{element}</ProductsWorkspaceShell>;
}

/** Nome de cada tela do modo vendedor na faixa de contexto da casca. */
const VENDER_TITLES: Readonly<Record<string, string>> = {
  "vender.home": "Hoje",
  "vender.customers": "Carteira",
  "vender.sales": "Minhas vendas",
  "vender.field": "Campo",
};

/** Cockpit do lead: o nome do atendimento aberto, ou "Atendimento" enquanto não há pin. */
function VenderLeadRoute({ children }: { children: ReactNode }) {
  const { leadId } = useParams();
  const { pins } = useOpenLeads();
  const name = pins.find((item) => item.leadId === leadId)?.name;
  return (
    <VenderWorkspaceShell title={name || "Atendimento"} fullHeight>
      {children}
    </VenderWorkspaceShell>
  );
}

/**
 * Inbox dentro da casca do vendedor: com a flag eva.vender_v1 ligada, perfil permitido e o
 * contexto "Atuar como" em vendedor, envolve a tela; senão devolve a tela como estava.
 */
export function VenderInboxShell({ children }: { children: ReactNode }) {
  const mode = useVenderModeActive();
  if (mode.isLoading) return <V11ReadModelLoading />;
  if (mode.active) {
    return (
      <VenderWorkspaceShell title="Conversas" fullHeight>
        {children}
      </VenderWorkspaceShell>
    );
  }
  return <>{children}</>;
}

function venderElement(moduleKey: string, page: ReactNode) {
  const guarded = (
    <V11ModuleRouteGuard moduleKey={moduleKey}>
      {moduleKey === "vender.lead" ? (
        <VenderLeadRoute>{page}</VenderLeadRoute>
      ) : (
        <VenderWorkspaceShell title={VENDER_TITLES[moduleKey] ?? "Eva Vende"}>
          {page}
        </VenderWorkspaceShell>
      )}
    </V11ModuleRouteGuard>
  );
  // Campo exige as duas flags: o modo vendedor e o campo.
  return moduleKey === "vender.field" ? (
    <V11ModuleRouteGuard moduleKey="vender.home">{guarded}</V11ModuleRouteGuard>
  ) : (
    guarded
  );
}

// Rotas fixas (vendas, clientes, campo) ganham de /vender/:leadId: o react-router ordena
// segmento estatico antes de dinamico, independente da ordem desta lista.
const VENDER_ROUTE_DEFINITIONS = [
  { moduleKey: "vender.home", path: VENDER_ROUTES.home, page: implemented.get("vender.home") },
  { moduleKey: "vender.lead", path: "/vender/:leadId", page: implemented.get("vender.lead") },
  { moduleKey: "vender.sales", path: VENDER_ROUTES.sales, page: implemented.get("vender.sales") },
  {
    moduleKey: "vender.customers",
    path: VENDER_ROUTES.customers,
    page: implemented.get("vender.customers"),
  },
  { moduleKey: "vender.field", path: VENDER_ROUTES.field, page: implemented.get("vender.field") },
].map(({ moduleKey, path, page }) => ({
  moduleKey,
  path,
  element: venderElement(moduleKey, page),
}));

const GENERIC_PLANNED_ROUTES = EVA_V11_MODULES.filter(
  (module) =>
    !module.key.startsWith("vender.") &&
    module.key !== "academy" &&
    module.key !== "academy.admin" &&
    // Gestão MobiPedidos: rotas explícitas abaixo (sem flag, como a Academy).
    module.key !== "mobipedidos.gestao" &&
    // Clínica: rotas explícitas abaixo (casca atrás da flag eva.clinic_backoffice).
    module.key !== "clinic.admin" &&
    // Clientes e instâncias: rota explícita no espaço Produtos (atrás da flag eva.produtos_instancias).
    module.key !== "products.instances",
).map((module) => {
  const content = implemented.get(module.key) ?? <V11ModuleScaffold moduleKey={module.key} />;
  const element =
    module.key === "seller.home" ? (
      <VenderFlagRedirect to={VENDER_ROUTES.home}>
        <CrmWorkspaceShell>{content}</CrmWorkspaceShell>
      </VenderFlagRedirect>
    ) : managementModuleKeys.has(module.key) ? (
      <ManagementWorkspaceShell>{content}</ManagementWorkspaceShell>
    ) : franchiseModuleKeys.has(module.key) ? (
      <FranchiseWorkspaceShell>{content}</FranchiseWorkspaceShell>
    ) : (
      content
    );

  const hiddenRedirect = getHiddenWorkspaceRedirect(module.path);
  if (hiddenRedirect) {
    return {
      moduleKey: module.key,
      path: module.path,
      element: <Navigate to={hiddenRedirect} replace />,
    };
  }

  return {
    moduleKey: module.key,
    path: module.path,
    element: (
      <V11ModuleRouteGuard moduleKey={module.key}>
        {guardedFinanceKeys.has(module.key as FinanceWorkspaceRouteKey)
          ? financeWorkspaceElement(module.key as FinanceWorkspaceRouteKey, element)
          : element}
      </V11ModuleRouteGuard>
    ),
  };
});

export const EVA_V11_PLANNED_ROUTES = [...GENERIC_PLANNED_ROUTES, ...VENDER_ROUTE_DEFINITIONS];

export const EVA_V11_FINANCE_OPERATION_ROUTES = [
  {
    key: "finance.operation.root",
    path: "/financeiro/operacao",
    element: financeWorkspaceElement(
      "finance.operation",
      <Navigate to="/financeiro/operacao/contratos" replace />,
    ),
  },
  {
    key: "finance.operation.contracts",
    path: "/financeiro/operacao/contratos",
    element: financeWorkspaceElement("finance.operation", <FinanceOperationContractsPage />),
  },
  {
    key: "finance.operation.receivables",
    path: "/financeiro/operacao/receber",
    element: financeWorkspaceElement("finance.operation", <FinanceOperationReceivablesPage />),
  },
  {
    key: "finance.operation.payables",
    path: "/financeiro/operacao/pagar",
    element: financeWorkspaceElement("finance.operation", <FinanceOperationPayablesPage />),
  },
  {
    key: "finance.operation.approvals",
    path: "/financeiro/operacao/aprovacoes",
    element: financeWorkspaceElement("finance.operation", <FinanceOperationApprovalsPage />),
  },
] as const;

export const EVA_V11_FINANCE_BALANCE_ROUTES = [
  {
    key: "finance.balance",
    path: "/financeiro/saldos",
    element: financeWorkspaceElement("finance.balance", <FinanceBalancesV11Page />),
  },
] as const;

const OPERATING_DOMAIN_ROUTE_DEFINITIONS = [
  {
    moduleKey: "company",
    path: "/empresa",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {managementShell(<CompanyCLevelSpacePage />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "company.data",
    path: "/empresa/dados",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {managementShell(<CompanyDataV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "eva-system.blacklist",
    path: "/sistema/blacklist",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<BlacklistEvaV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "eva-system.ajustes",
    path: "/sistema/ajustes",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<AjustesHubV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "eva-system",
    path: "/sistema",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<EvaSystemCLevelSpacePage />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.company-docs",
    path: "/documentacao",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        <CompanyDocsV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.company-docs.doc",
    path: "/documentacao/:slug",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        <CompanyDocsV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.manual",
    path: "/sistema/manual",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        <EvaManualV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.manual.chapter",
    path: "/sistema/manual/:capitulo",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        <EvaManualV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.bussola",
    path: "/sistema/bussola",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        <BussolaV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.health",
    path: "/sistema/saude",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<SystemHealthV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    // Frente W2 (26/10): Flow e Agentes, dentro do Sistema EVA.
    moduleKey: "system.fluxos",
    path: "/fluxos",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<FluxosV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.design-system",
    path: "/sistema/design-system",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<DesignSystemV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "system.live-map",
    path: "/sistema/live-map",
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        {systemShell(<EvaLiveMapV11Page />)}
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "executive.cockpit",
    path: "/cockpit",
    // Tela do dono: só a Diretoria (admin e C-Level). Antes qualquer perfil logado abria o endereço
    // e só a RLS limitava os números.
    element: (
      <V11ModuleRouteGuard moduleKey="management.home" fallbackPath="/dashboard/operacional">
        <CockpitV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "crm.customers",
    path: "/crm/clientes",
    element: crmShell(<CustomersCockpitV11Page />),
  },
  {
    moduleKey: "crm.customer360",
    path: "/crm/clientes/:id",
    element: crmShell(<Customer360V11Page />),
  },
  { moduleKey: "crm.proposals", path: "/crm/propostas", element: crmShell(<ProposalsV11Page />) },
  {
    moduleKey: "crm.partners",
    path: "/crm/parceiros",
    element: crmShell(<PartnerChannelWorkspaceV11Page />),
  },
  {
    moduleKey: "crm.acquisition",
    path: "/crm/aquisicao",
    element: crmShell(<AcquisitionV11Page />),
  },
  {
    moduleKey: "crm.configuration",
    path: "/crm/configuracoes",
    element: crmShell(<CrmConfigurationV11Page />),
  },
  {
    moduleKey: "products",
    path: "/produtos",
    element: productsShell(<ProductOperatingSystemV11Page />),
  },
  {
    moduleKey: "products.mobimedical",
    path: "/produtos/mobimedical",
    element: productsShell(<ProductOperatingSystemV11Page productCode="MOBIMEDICAL" />),
  },
  {
    moduleKey: "products.mobimedical",
    path: "/produtos/mobimedical/planos",
    element: productsShell(<MobiMedicalPlansV11Page />),
  },
  {
    moduleKey: "products.instances",
    path: "/produtos/instancias",
    element: productsShell(
      <V11ModuleRouteGuard moduleKey="products.instances" fallbackPath="/produtos">
        <ProductInstancesV11Page />
      </V11ModuleRouteGuard>,
    ),
  },
  {
    moduleKey: "products.mobipedidos",
    path: "/produtos/mobipedidos",
    element: productsShell(<ProductOperatingSystemV11Page productCode="MOBIPEDIDOS" />),
  },
  // Cardápio Digital is MobiPedidos (CARDAPIO_DIGITAL is an alias); old links keep working.
  {
    moduleKey: "products.mobipedidos",
    path: "/produtos/cardapio",
    element: <Navigate to="/produtos/mobipedidos" replace />,
  },
  {
    moduleKey: "products.freemobi",
    path: "/produtos/freemobi",
    element: productsShell(<ProductOperatingSystemV11Page productCode="FREEMOBI" />),
  },
  {
    moduleKey: "products.cruzeiro_life",
    path: "/produtos/cruzeiro-life",
    element: productsShell(<ProductOperatingSystemV11Page productCode="CRUZEIRO_LIFE" />),
  },
  {
    moduleKey: "products.academy",
    path: "/produtos/academy",
    element: productsShell(<ProductOperatingSystemV11Page productCode="ACADEMY" />),
  },
  {
    moduleKey: "work.actions",
    path: "/trabalho",
    element: managementShell(<WorkActionCenterV11Page />),
  },
  {
    moduleKey: "work.projects",
    path: "/trabalho/projetos",
    element: managementShell(<PortfolioProjectsV11Page />),
  },
  {
    moduleKey: "work.notifications",
    path: "/notificacoes",
    element: managementShell(<WorkActionCenterV11Page />),
  },
  {
    moduleKey: "strategy",
    path: "/gestao/estrategia",
    element: managementShell(<StrategyWorkspaceV11Page />),
  },
  { moduleKey: "people", path: "/pessoas", element: managementShell(<PeopleHubV11Page />) },
  // Academy inventory: { moduleKey: "academy", path: "/academy" }.
  {
    moduleKey: "academy",
    path: "/academy",
    element: (
      <V11ModuleRouteGuard moduleKey="academy">
        <AcademyNativeV11Page />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "academy.admin",
    path: "/gestao/academy",
    element: (
      <V11ModuleRouteGuard moduleKey="academy.admin">
        {/* A administração de cursos, módulos e aulas mora em Produtos → Academy (F2). */}
        <Navigate to="/produtos/academy?ajuste=academy" replace />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "clinic.admin",
    path: "/clinica",
    element: (
      <V11ModuleRouteGuard moduleKey="clinic.admin">
        <ClinicaFlagRoute
          legacy={managementShell(<ClinicAdminWorkspaceV11Page />)}
          casca={
            <ClinicaGestaoShell>
              <ClinicaGestaoV11Page />
            </ClinicaGestaoShell>
          }
        />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "clinic.admin.pendencies",
    path: "/clinica/pendencias",
    element: (
      <V11ModuleRouteGuard moduleKey="clinic.admin">
        <ClinicaFlagRoute
          legacy={<Navigate to="/clinica" replace />}
          casca={<ClinicaPendenciesRoute />}
        />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "clinic.admin.patients",
    path: "/clinica/pacientes",
    element: (
      <V11ModuleRouteGuard moduleKey="clinic.admin">
        <ClinicaFlagRoute
          legacy={<Navigate to="/clinica" replace />}
          casca={<ClinicaPatientsRoute />}
        />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "clinic.admin.consultations",
    path: "/clinica/consultas",
    element: (
      <V11ModuleRouteGuard moduleKey="clinic.admin">
        <ClinicaFlagRoute
          legacy={<Navigate to="/clinica" replace />}
          casca={<ClinicaConsultationsRoute />}
        />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "clinic.admin.lsx",
    path: "/clinica/lsx",
    element: (
      <V11ModuleRouteGuard moduleKey="clinic.admin">
        <ClinicaFlagRoute legacy={<Navigate to="/clinica" replace />} casca={<ClinicaLsxRoute />} />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "clinic.admin.settings",
    path: "/clinica/ajustes",
    element: (
      <V11ModuleRouteGuard moduleKey="clinic.admin">
        <ClinicaFlagRoute
          legacy={<Navigate to="/clinica" replace />}
          casca={<ClinicaSettingsRoute />}
        />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao",
    path: "/mobipedidos",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosGestaoShell>
          <MobiPedidosGestaoV11Page />
        </MobiPedidosGestaoShell>
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao.stores",
    path: "/mobipedidos/lojas",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosStoresRoute />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao.store",
    path: "/mobipedidos/lojas/:restaurantId",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosStoreDetailRoute />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao.onboarding",
    path: "/mobipedidos/implantacao",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosOnboardingRoute />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao.pendencies",
    path: "/mobipedidos/pendencias",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosPendenciesRoute />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao.health",
    path: "/mobipedidos/saude",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosHealthRoute />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "mobipedidos.gestao.subscriptions",
    path: "/mobipedidos/assinaturas",
    element: (
      <V11ModuleRouteGuard moduleKey="mobipedidos.gestao">
        <MobiPedidosSubscriptionsRoute />
      </V11ModuleRouteGuard>
    ),
  },
  {
    moduleKey: "operations.control",
    path: "/operacao",
    element: <OperationsControlTowerV11Page />,
  },
  {
    moduleKey: "operations.post-sale",
    path: "/operacao/pos-venda",
    element: <PostSaleWorkspaceV11Page />,
  },
  {
    moduleKey: "operations.support",
    path: "/operacao/suporte",
    element: <SupportWorkspaceV11Page />,
  },
  {
    moduleKey: "operations.billing",
    path: "/operacao/cobranca",
    element: <BillingOperationsV11Page />,
  },
  {
    moduleKey: "operations.provider",
    path: "/operacao/providers",
    element: <ProviderReadinessV11Page />,
  },
  {
    moduleKey: "operations.handoff",
    path: "/operacao/handoffs",
    element: <HandoffRecoveryV11Page />,
  },
  {
    moduleKey: "automation.agent-factory",
    path: "/agentes/factory",
    element: <AgentFactoryV11Page />,
  },
  {
    moduleKey: "automation.workflows",
    path: "/agentes/workflows",
    element: <WorkflowStudioV11Page />,
  },
  {
    moduleKey: "integrations",
    path: "/integracoes",
    element: systemShell(<AdminIntegrationsV11Page />),
  },
  {
    moduleKey: "integrations.public-data",
    path: "/integracoes/dados-publicos",
    element: <TrustedPublicDataIntegrationV11Page />,
  },
  { moduleKey: "integrations.mcp", path: "/integracoes/mcp", element: <McpControlPlaneV11Page /> },
  {
    moduleKey: "integrations.notion",
    path: "/integracoes/notion",
    element: <NotionIntegrationV11Page />,
  },
  {
    moduleKey: "governance",
    path: "/governanca",
    element: managementShell(<GovernanceWorkspaceV11Page />),
  },
  {
    moduleKey: "governance.data",
    path: "/governanca/dados",
    element: managementShell(<DataGovernanceV11Page />),
  },
  {
    moduleKey: "governance.security",
    path: "/governanca/seguranca",
    element: managementShell(<SecurityControlV11Page />),
  },
  {
    moduleKey: "governance.rollout",
    path: "/governanca/rollout",
    element: managementShell(<RolloutGovernanceV11Page />),
  },
  {
    moduleKey: "governance.contracts",
    path: "/governanca/contratos",
    element: managementShell(<ContractsObligationsV11Page />),
  },
  {
    moduleKey: "finance.treasury",
    path: "/financeiro/treasury",
    element: financeShell(<TreasuryControlsV11Page />),
  },
  {
    moduleKey: "finance.collections",
    path: "/financeiro/cobranca",
    element: financeShell(<CollectionsV11Page />),
  },
  {
    moduleKey: "finance.suppliers",
    path: "/financeiro/fornecedores",
    element: financeShell(<SuppliersV11Page />),
  },
  {
    moduleKey: "finance.documents",
    path: "/financeiro/documentos",
    element: financeShell(<FinanceDocumentsV11Page />),
  },
  {
    moduleKey: "finance.expenses",
    path: "/financeiro/despesas",
    element: financeShell(<ExpensesReimbursementsV11Page />),
  },
  {
    moduleKey: "finance.cards",
    path: "/financeiro/cartoes-adiantamentos",
    element: financeShell(<CardsAdvancesV11Page />),
  },
  {
    moduleKey: "finance.assets",
    path: "/financeiro/ativos",
    element: financeShell(<FinanceAssetsV11Page />),
  },
  {
    moduleKey: "finance.allocations",
    path: "/financeiro/rateios",
    element: financeShell(<CostAllocationsV11Page />),
  },
  {
    moduleKey: "finance.close",
    path: "/financeiro/fechamento",
    element: financeWorkspaceElement("finance.close", <FinanceMonthCloseControlV11Page />),
  },
  {
    moduleKey: "finance.intercompany",
    path: "/financeiro/intercompany",
    element: financeShell(<IntercompanyControlV11Page />),
  },
  {
    moduleKey: "finance.accounting",
    path: "/financeiro/contabilidade",
    element: financeShell(<AccountingBridgeV11Page />),
  },
] as const;

export const EVA_OPERATING_DOMAIN_ROUTES = OPERATING_DOMAIN_ROUTE_DEFINITIONS.map((route) => {
  const hiddenRedirect = getHiddenWorkspaceRedirect(route.path);
  return hiddenRedirect ? { ...route, element: <Navigate to={hiddenRedirect} replace /> } : route;
});
