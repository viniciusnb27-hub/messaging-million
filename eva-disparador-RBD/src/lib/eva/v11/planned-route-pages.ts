// Every page of the v11 routes loads on demand. planned-routes is imported by
// App.tsx, so importing the pages directly put all of them (finance, franchise,
// BI, academy, company docs with react-markdown...) in the entry bundle that
// the patient portal also downloads.
import { lazy } from "react";

export const FinanceOperationApprovalsPage = lazy(() =>
  import("@/pages/v11/finance-operation/routes").then((m) => ({
    default: m.FinanceOperationApprovalsPage,
  })),
);
export const FinanceOperationContractsPage = lazy(() =>
  import("@/pages/v11/finance-operation/routes").then((m) => ({
    default: m.FinanceOperationContractsPage,
  })),
);
export const FinanceOperationPayablesPage = lazy(() =>
  import("@/pages/v11/finance-operation/routes").then((m) => ({
    default: m.FinanceOperationPayablesPage,
  })),
);
export const FinanceOperationReceivablesPage = lazy(() =>
  import("@/pages/v11/finance-operation/routes").then((m) => ({
    default: m.FinanceOperationReceivablesPage,
  })),
);
export const FinanceControlV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceControlV11Page"),
);
export const FinanceCashV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceCashV11Page"),
);
export const FinanceBudgetV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceBudgetV11Page"),
);
export const FinanceDebtsV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceDebtsV11Page"),
);
export const FinanceManagementV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceManagementV11Page"),
);
export const FinanceBalancesV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceBalancesV11Page"),
);
export const FinancePeopleV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinancePeopleV11Page"),
);
export const FinanceUnitsV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinanceUnitsV11Page"),
);
export const FinancialIntelligenceOperatingSystemV11Page = lazy(
  () => import("@/pages/v11/finance-workspace/FinancialIntelligenceOperatingSystemV11Page"),
);
export const FinanceCentersV11Page = lazy(() => import("@/pages/v11/FinanceCentersV11Page"));
export const DreV11Page = lazy(() => import("@/pages/v11/DreV11Page"));
export const NfseV11Page = lazy(() => import("@/pages/v11/NfseV11Page"));
export const ExecutiveBiV11Page = lazy(() => import("@/pages/v11/ExecutiveBiV11Page"));
export const FranchiseFinanceV11Page = lazy(() => import("@/pages/v11/FranchiseFinanceV11Page"));
export const SellerHomeV11Page = lazy(() => import("@/pages/v11/SellerHomeV11Page"));
export const EquipeRevendasV11Page = lazy(() => import("@/pages/v11/EquipeRevendasV11Page"));
export const GoalsV11Page = lazy(() => import("@/pages/v11/GoalsV11Page"));
export const FranchiseHomeV11Page = lazy(() => import("@/pages/v11/FranchiseHomeV11Page"));
export const FranquiaRevendaV11Page = lazy(() => import("@/pages/v11/FranquiaRevendaV11Page"));
export const FranquiaUnidadeV11Page = lazy(() => import("@/pages/v11/FranquiaUnidadeV11Page"));
export const ConversationQualityV11Page = lazy(
  () => import("@/pages/v11/ConversationQualityV11Page"),
);
export const DiretoriaHistoricoAcoesV11Page = lazy(
  () => import("@/pages/v11/DiretoriaHistoricoAcoesV11Page"),
);
export const FranchiseBiV11Page = lazy(() => import("@/pages/v11/FranchiseBiV11Page"));
export const FranchiseManagementSummaryV11Page = lazy(
  () => import("@/pages/v11/FranchiseManagementSummaryV11Page"),
);
export const RevendaManagementV11Page = lazy(() => import("@/pages/v11/RevendaManagementV11Page"));
export const AcademyNativeV11Page = lazy(() => import("@/pages/v11/AcademyNativeV11Page"));
export const AcademyAdminV11Page = lazy(() => import("@/pages/v11/AcademyAdminV11Page"));
export const AgentFactoryV11Page = lazy(() => import("@/pages/v11/AgentFactoryV11Page"));
export const ClinicAdminWorkspaceV11Page = lazy(
  () => import("@/pages/v11/ClinicAdminWorkspaceV11Page"),
);
export const ClinicaGestaoV11Page = lazy(() => import("@/pages/v11/ClinicaGestaoV11Page"));
export const MobiPedidosGestaoV11Page = lazy(() => import("@/pages/v11/MobiPedidosGestaoV11Page"));
export const Customer360V11Page = lazy(() => import("@/pages/v11/Customer360V11Page"));
export const CustomersCockpitV11Page = lazy(() => import("@/pages/v11/CustomersCockpitV11Page"));
export const ProductOperatingSystemV11Page = lazy(
  () => import("@/pages/v11/ProductOperatingSystemV11Page"),
);
export const MobiMedicalPlansV11Page = lazy(() => import("@/pages/v11/MobiMedicalPlansV11Page"));
export const ProductInstancesV11Page = lazy(() => import("@/pages/v11/ProductInstancesV11Page"));
export const FinanceMonthCloseControlV11Page = lazy(
  () => import("@/pages/v11/FinanceMonthCloseControlV11Page"),
);
export const IntercompanyControlV11Page = lazy(
  () => import("@/pages/v11/IntercompanyControlV11Page"),
);
export const RolloutGovernanceV11Page = lazy(() => import("@/pages/v11/RolloutGovernanceV11Page"));
export const SecurityControlV11Page = lazy(() => import("@/pages/v11/SecurityControlV11Page"));
export const McpControlPlaneV11Page = lazy(() => import("@/pages/v11/McpControlPlaneV11Page"));
export const WorkflowStudioV11Page = lazy(() => import("@/pages/v11/WorkflowStudioV11Page"));
export const TrustedPublicDataIntegrationV11Page = lazy(
  () => import("@/pages/v11/TrustedPublicDataIntegrationV11Page"),
);
export const AdminIntegrationsV11Page = lazy(() => import("@/pages/v11/AdminIntegrationsV11Page"));
export const AccountingBridgeV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.AccountingBridgeV11Page })),
);
export const AcquisitionV11Page = lazy(() => import("@/pages/v11/AcquisitionV11Page"));
export const BillingOperationsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.BillingOperationsV11Page })),
);
export const CardsAdvancesV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.CardsAdvancesV11Page })),
);
export const CollectionsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.CollectionsV11Page })),
);
export const ContractsObligationsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({
    default: m.ContractsObligationsV11Page,
  })),
);
export const CostAllocationsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.CostAllocationsV11Page })),
);
export const CrmConfigurationV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.CrmConfigurationV11Page })),
);
export const DataGovernanceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.DataGovernanceV11Page })),
);
export const ExpensesReimbursementsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({
    default: m.ExpensesReimbursementsV11Page,
  })),
);
export const FinanceAssetsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.FinanceAssetsV11Page })),
);
export const FinanceDocumentsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.FinanceDocumentsV11Page })),
);
export const HandoffRecoveryV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.HandoffRecoveryV11Page })),
);
export const HrWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.HrWorkspaceV11Page })),
);
export const NotionIntegrationV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.NotionIntegrationV11Page })),
);
export const PartnerChannelWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({
    default: m.PartnerChannelWorkspaceV11Page,
  })),
);
export const PeopleHubV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.PeopleHubV11Page })),
);
export const PortfolioProjectsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.PortfolioProjectsV11Page })),
);
export const PostSaleWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.PostSaleWorkspaceV11Page })),
);
export const ProposalsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.ProposalsV11Page })),
);
export const ProviderReadinessV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.ProviderReadinessV11Page })),
);
export const StrategyWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.StrategyWorkspaceV11Page })),
);
export const SuppliersV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.SuppliersV11Page })),
);
export const SupportWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.SupportWorkspaceV11Page })),
);
export const TendersWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.TendersWorkspaceV11Page })),
);
export const TreasuryControlsV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.TreasuryControlsV11Page })),
);
export const WorkActionCenterV11Page = lazy(() =>
  import("@/pages/v11/OperatingDomainPages").then((m) => ({ default: m.WorkActionCenterV11Page })),
);
export const GovernanceWorkspaceV11Page = lazy(() =>
  import("@/pages/v11/OperatingHubPages").then((m) => ({ default: m.GovernanceWorkspaceV11Page })),
);
export const OperationsControlTowerV11Page = lazy(() =>
  import("@/pages/v11/OperatingHubPages").then((m) => ({
    default: m.OperationsControlTowerV11Page,
  })),
);
export const OrchestraV11Page = lazy(() => import("@/pages/v11/OrchestraV11Page"));
export const EvaLiveMapV11Page = lazy(() => import("@/pages/v11/EvaLiveMapV11Page"));
export const SystemHealthV11Page = lazy(() => import("@/pages/v11/SystemHealthV11Page"));
export const DesignSystemV11Page = lazy(() => import("@/pages/v11/DesignSystemV11Page"));
export const CockpitV11Page = lazy(() => import("@/pages/v11/CockpitV11Page"));
export const CompanyDataV11Page = lazy(() => import("@/pages/v11/CompanyDataV11Page"));
export const CompanyCLevelSpacePage = lazy(() =>
  import("@/pages/v11/CLevelSpacesPage").then((m) => ({ default: m.CompanyCLevelSpacePage })),
);
export const EvaSystemCLevelSpacePage = lazy(() =>
  import("@/pages/v11/CLevelSpacesPage").then((m) => ({ default: m.EvaSystemCLevelSpacePage })),
);
export const CompanyDocsV11Page = lazy(() => import("@/pages/v11/CompanyDocsV11Page"));
export const EvaManualV11Page = lazy(() => import("@/pages/v11/EvaManualV11Page"));
export const BussolaV11Page = lazy(() => import("@/pages/v11/BussolaV11Page"));
export const FluxosV11Page = lazy(() => import("@/pages/v11/FluxosV11Page"));
export const BlacklistEvaV11Page = lazy(() => import("@/pages/v11/BlacklistEvaV11Page"));
export const AjustesHubV11Page = lazy(() => import("@/pages/v11/AjustesHubV11Page"));
