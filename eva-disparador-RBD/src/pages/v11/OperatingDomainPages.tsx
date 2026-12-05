import {
  OperatingWorkspacePage,
  type OperatingWorkspaceConfig,
} from "@/components/eva/OperatingWorkspacePage";

function page(config: OperatingWorkspaceConfig) {
  return function EvaOperatingDomainPage() {
    return <OperatingWorkspacePage config={config} />;
  };
}

export const ProposalsV11Page = page({
  workspace: "crm.proposals",
  title: "Propostas",
  description:
    "Propostas comerciais versionadas no contexto da empresa e do cliente, com mutações pelo Command Bus.",
  createCommandType: "crm.proposal.upsert",
  aggregateType: "crm.proposal",
  createLabel: "Nova proposta",
  supportsAmount: true,
  supportsDueDate: true,
});

export const PartnerChannelWorkspaceV11Page = page({
  workspace: "crm.partners",
  title: "Parceiros e canais",
  description: "Parcerias, canais e atribuição comercial com trilha de eventos e governança.",
  createCommandType: "crm.partner.upsert",
  aggregateType: "crm.partner",
  createLabel: "Novo parceiro",
});

export const CrmConfigurationV11Page = page({
  workspace: "crm.configuration",
  title: "Configurações comerciais",
  description: "Regras operacionais do CRM. Mudanças de maior risco permanecem maker-checker.",
  createCommandType: "crm.configuration.upsert",
  aggregateType: "crm.configuration",
  createLabel: "Nova configuração",
});

export const PeopleHubV11Page = page({
  workspace: "people.hub",
  title: "Pessoas",
  description:
    "Visão operacional de pessoas, responsabilidades e vínculos com Academy, vendas e operação.",
  createCommandType: "people.profile.upsert",
  aggregateType: "people.profile",
  createLabel: "Novo registro de pessoa",
});

export const HrWorkspaceV11Page = page({
  workspace: "hr.operations",
  title: "RH operacional",
  description:
    "Regime, atribuições e controles de RH; remuneração financeira continua governada pelo Finance V11.",
  createCommandType: "hr.assignment.upsert",
  aggregateType: "hr.assignment",
  createLabel: "Nova atribuição",
  supportsDueDate: true,
});

export const PostSaleWorkspaceV11Page = page({
  workspace: "operations.post-sale",
  title: "Pós-venda",
  description: "Onboarding, ativação, renovação, expansão, reativação e riscos pós-venda.",
  createCommandType: "operations.post-sale.upsert",
  aggregateType: "operations.post-sale",
  createLabel: "Novo caso pós-venda",
  supportsDueDate: true,
});

export const SupportWorkspaceV11Page = page({
  workspace: "operations.support",
  title: "Suporte",
  description: "Fila de suporte com ownership, prioridade, SLA e histórico no Event Ledger.",
  createCommandType: "operations.support.upsert",
  aggregateType: "operations.support",
  createLabel: "Novo caso",
  supportsDueDate: true,
});

export const BillingOperationsV11Page = page({
  workspace: "operations.billing",
  title: "Cobrança operacional",
  description:
    "Ações de cobrança e disputas ligadas aos recebíveis do Finance V11, sem segundo ledger.",
  createCommandType: "operations.billing.upsert",
  aggregateType: "operations.billing",
  createLabel: "Novo caso de cobrança",
  supportsAmount: true,
  supportsDueDate: true,
});

export const HandoffRecoveryV11Page = page({
  workspace: "operations.handoff",
  title: "Handoffs e recuperação",
  description: "SLA, ownership, escalonamento e recuperação de handoffs humano/agente/provedor.",
  createCommandType: "operations.handoff.upsert",
  aggregateType: "operations.handoff",
  createLabel: "Novo handoff",
  supportsDueDate: true,
});

export const ProviderReadinessV11Page = page({
  workspace: "operations.provider-readiness",
  title: "Prontidão dos provedores",
  description: "Readiness, reconciliação e estados UNKNOWN sem blind retry.",
  createCommandType: "operations.provider-readiness.upsert",
  aggregateType: "operations.provider-readiness",
  createLabel: "Registrar readiness",
});

export const WorkActionCenterV11Page = page({
  workspace: "work.actions",
  title: "Central de trabalho",
  description: "Ações, decisões e pendências transversais da EVA, priorizadas por risco e prazo.",
  createCommandType: "work.action.upsert",
  aggregateType: "work.action",
  createLabel: "Nova ação",
  supportsDueDate: true,
});

export const PortfolioProjectsV11Page = page({
  workspace: "work.projects",
  title: "Portfólio e projetos",
  description:
    "Projetos, workstreams, sprints e marcos conectados a objetivos e benefícios esperados.",
  createCommandType: "work.project.upsert",
  aggregateType: "work.project",
  createLabel: "Novo projeto",
  supportsAmount: true,
  supportsDueDate: true,
});

export const StrategyWorkspaceV11Page = page({
  workspace: "strategy.objectives",
  title: "Estratégia",
  description: "Objetivos, KPIs, decisões e hipóteses estratégicas com owner, fonte e prazo.",
  createCommandType: "strategy.objective.upsert",
  aggregateType: "strategy.objective",
  createLabel: "Novo objetivo",
  supportsDueDate: true,
});

export const ManagementBiWorkspaceV11Page = page({
  workspace: "strategy.bi",
  title: "BI executivo — decisões",
  description:
    "Anotações de decisão e leitura executiva sobre métricas; os números continuam nos read models canônicos.",
  createCommandType: "management.bi-note.upsert",
  aggregateType: "strategy.bi-note",
  createLabel: "Registrar decisão",
});

export const TendersWorkspaceV11Page = page({
  workspace: "legal.tenders",
  title: "Licitações",
  description: "Oportunidades, documentos, prazos, riscos e decisões de licitações.",
  createCommandType: "legal.tender.upsert",
  aggregateType: "legal.tender",
  createLabel: "Nova licitação",
  supportsAmount: true,
  supportsDueDate: true,
});

export const ContractsObligationsV11Page = page({
  workspace: "governance.contracts",
  title: "Contratos e obrigações",
  description:
    "Contratos, aditivos, obrigações, renovações e alertas; documento assinado é preservado como evidência.",
  createCommandType: "governance.contract.upsert",
  aggregateType: "governance.contract",
  createLabel: "Novo contrato",
  supportsAmount: true,
  supportsDueDate: true,
});

export const DataGovernanceV11Page = page({
  workspace: "governance.data",
  title: "Governança de dados",
  description:
    "Qualidade, resolução de entidades, conflitos de identidade e evidência de correção.",
  createCommandType: "governance.data-quality.upsert",
  aggregateType: "governance.data-quality",
  createLabel: "Nova ocorrência",
});

export const SecurityWorkspaceV11Page = page({
  workspace: "governance.security",
  title: "Security Center",
  description:
    "Findings, incidentes, hardening, retenção e riscos. Secrets nunca são exibidos em plaintext.",
  createCommandType: "governance.security-finding.upsert",
  aggregateType: "security.finding",
  createLabel: "Novo finding",
  supportsDueDate: true,
});

export const RolloutSwitchboardV11Page = page({
  workspace: "governance.rollout",
  title: "Rollout e efeitos",
  description:
    "Registro das decisões de rollout. Ativação real continua exigindo o switchboard e o GO específico do efeito/provedor.",
  createCommandType: "governance.rollout-note.upsert",
  aggregateType: "governance.rollout",
  createLabel: "Registrar decisão de rollout",
});

export const IntegrationsControlCenterV11Page = page({
  workspace: "integrations.registry",
  title: "Central de integrações",
  description: "Inventário e readiness de integrações; credenciais permanecem no secret boundary.",
  createCommandType: "integrations.registry.upsert",
  aggregateType: "integrations.registry",
  createLabel: "Nova integração",
});

export const McpControlPlaneV11Page = page({
  workspace: "integrations.mcp",
  title: "MCP Control Plane",
  description:
    "Servers, tools, capabilities e políticas. Generic SQL e tools desconhecidas permanecem deny-by-default.",
  createCommandType: "integrations.mcp-note.upsert",
  aggregateType: "integrations.mcp",
  createLabel: "Registrar política MCP",
});

export const NotionIntegrationV11Page = page({
  workspace: "integrations.notion",
  title: "Notion governado",
  description:
    "Notion funciona como superfície governada de proposta/consulta; Éden continua sendo a verdade canônica.",
  createCommandType: "integrations.notion-note.upsert",
  aggregateType: "integrations.notion",
  createLabel: "Registrar integração",
});

export const WorkflowStudioWorkspaceV11Page = page({
  workspace: "automation.workflows",
  title: "Workflow Studio",
  description:
    "Visão operacional de versões e execuções. Publicações imutáveis são geridas pelos RPCs de lifecycle.",
  createCommandType: "automation.workflow-note.upsert",
  aggregateType: "automation.workflow",
  createLabel: "Nova nota de workflow",
});

export const TreasuryControlsV11Page = page({
  workspace: "finance.treasury",
  title: "Tesouraria",
  description:
    "Controles e decisões de liquidez sobre os read models do Finance V11; não é um segundo caixa.",
  createCommandType: "finance.treasury-control.upsert",
  aggregateType: "finance.treasury-control",
  createLabel: "Novo controle",
  supportsAmount: true,
  supportsDueDate: true,
});

export const CollectionsV11Page = page({
  workspace: "finance.collections",
  title: "Cobrança financeira",
  description: "Aging, acordos e disputas conectados aos recebíveis canônicos.",
  createCommandType: "finance.collection.upsert",
  aggregateType: "finance.collection",
  createLabel: "Novo caso",
  supportsAmount: true,
  supportsDueDate: true,
});

export const SuppliersV11Page = page({
  workspace: "finance.suppliers",
  title: "Fornecedores",
  description:
    "Cadastro operacional e diligência de fornecedores sem duplicar o ledger de contas a pagar.",
  createCommandType: "finance.supplier.upsert",
  aggregateType: "finance.supplier",
  createLabel: "Novo fornecedor",
});

export const FinanceDocumentsV11Page = page({
  workspace: "finance.documents",
  title: "Documentos financeiros",
  description:
    "Notas, comprovantes, documentos fiscais e evidências ligadas aos lançamentos canônicos.",
  createCommandType: "finance.document.upsert",
  aggregateType: "finance.document",
  createLabel: "Novo documento",
  supportsAmount: true,
  supportsDueDate: true,
});

export const ExpensesReimbursementsV11Page = page({
  workspace: "finance.expenses",
  title: "Despesas e reembolsos",
  description: "Solicitações com maker-checker; aprovação não cria pagamento por si só.",
  createCommandType: "finance.expense.upsert",
  aggregateType: "finance.expense",
  createLabel: "Nova despesa",
  supportsAmount: true,
  supportsDueDate: true,
});

export const CardsAdvancesV11Page = page({
  workspace: "finance.cards-advances",
  title: "Cartões e adiantamentos",
  description: "Adiantamentos, cartões e prestação de contas sob aprovação financeira.",
  createCommandType: "finance.card-advance.upsert",
  aggregateType: "finance.card-advance",
  createLabel: "Novo adiantamento",
  supportsAmount: true,
  supportsDueDate: true,
});

export const FinanceAssetsV11Page = page({
  workspace: "finance.assets",
  title: "Ativos e prepaids",
  description:
    "CAPEX, ativos, prepaids e propostas de depreciação, sem lançamento paralelo ao Finance V11.",
  createCommandType: "finance.asset.upsert",
  aggregateType: "finance.asset",
  createLabel: "Novo ativo",
  supportsAmount: true,
});

export const CostAllocationsV11Page = page({
  workspace: "finance.allocations",
  title: "Rateios",
  description: "Drivers e decisões de rateio de custos compartilhados com versão e fonte.",
  createCommandType: "finance.allocation.upsert",
  aggregateType: "finance.allocation",
  createLabel: "Novo rateio",
  supportsAmount: true,
});

export const MonthCloseV11Page = page({
  workspace: "finance.close",
  title: "Fechamento",
  description:
    "Checklist, evidências e notas de fechamento. O lock efetivo usa o controle de período da diretoria.",
  createCommandType: "finance.close-note.upsert",
  aggregateType: "finance.close-note",
  createLabel: "Nova evidência",
  supportsDueDate: true,
});

export const IntercompanyV11Page = page({
  workspace: "finance.intercompany",
  title: "Intercompany",
  description:
    "Reconciliação bilateral e evidências entre empresas; nunca cria lançamento unilateral escondido.",
  createCommandType: "finance.intercompany-note.upsert",
  aggregateType: "finance.intercompany",
  createLabel: "Novo item",
  supportsAmount: true,
  supportsDueDate: true,
});

export const AccountingBridgeV11Page = page({
  workspace: "finance.accounting",
  title: "Ponte contábil e fiscal",
  description:
    "Pacotes, documentos e reconciliações para a contabilidade externa a partir do Finance V11.",
  createCommandType: "finance.accounting-bridge.upsert",
  aggregateType: "finance.accounting-bridge",
  createLabel: "Novo pacote",
  supportsDueDate: true,
});
