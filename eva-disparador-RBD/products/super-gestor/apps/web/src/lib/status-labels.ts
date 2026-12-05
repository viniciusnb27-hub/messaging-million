/**
 * Rótulos em português e tom do Badge para os códigos de domínio que o banco
 * devolve em inglês (ACTIVE, OVERDUE, IN_PROGRESS, CASH, WEEKLY etc.).
 *
 * Cada domínio tem seu mapa porque o mesmo código pode mudar de palavra:
 * "Ativa" para venda e locação, "Ativo" para contrato e ativo, "Em aberto"
 * para parcela. Código fora do mapa cai no mapa geral e, por último, vira um
 * texto legível (OUTRO_CODIGO -> "Outro codigo"), sem quebrar a tela.
 */

export type StatusTone = "neutral" | "success" | "warning" | "danger" | "info";

export interface StatusLabel {
  label: string;
  tone: StatusTone;
}

type StatusMap = Readonly<Record<string, StatusLabel>>;

function entry(label: string, tone: StatusTone = "neutral"): StatusLabel {
  return { label, tone };
}

/** Chave canônica: sem acento, caixa alta, separadores viram "_". */
export function normalizeStatusCode(code: string | null | undefined): string {
  return String(code ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .trim()
    .toUpperCase()
    .replace(/[^A-Z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
}

/**
 * Texto legível para um código desconhecido. Códigos em CAIXA_ALTA viram
 * "Caixa alta"; texto que já veio escrito (com minúsculas) fica como está.
 */
export function humanizeStatusCode(code: string | null | undefined): string {
  const raw = String(code ?? "").trim();
  if (!raw) return "—";
  if (/[a-zà-ÿ]/.test(raw) && !raw.includes("_")) return raw;
  const words = raw.replace(/[_-]+/g, " ").replace(/\s+/g, " ").trim().toLocaleLowerCase("pt-BR");
  return words.charAt(0).toLocaleUpperCase("pt-BR") + words.slice(1);
}

/** Mapa geral: usado quando o domínio não conhece o código. Inclui apelidos em português. */
const generalStatus: StatusMap = {
  ACTIVE: entry("Ativo", "success"),
  ATIVO: entry("Ativo", "success"),
  INACTIVE: entry("Inativo"),
  INATIVO: entry("Inativo"),
  BLOCKED: entry("Bloqueado", "danger"),
  BLOQUEADO: entry("Bloqueado", "danger"),
  SUSPENDED: entry("Suspenso", "danger"),
  SUSPENSO: entry("Suspenso", "danger"),
  PENDING: entry("Pendente", "warning"),
  PENDENTE: entry("Pendente", "warning"),
  DRAFT: entry("Rascunho", "warning"),
  RASCUNHO: entry("Rascunho", "warning"),
  APPROVED: entry("Aprovado", "success"),
  APROVADO: entry("Aprovado", "success"),
  REJECTED: entry("Rejeitado", "danger"),
  EXPIRED: entry("Expirado"),
  CANCELLED: entry("Cancelado"),
  CANCELED: entry("Cancelado"),
  CANCELADO: entry("Cancelado"),
  COMPLETED: entry("Concluído", "success"),
  CONCLUIDO: entry("Concluído", "success"),
  OPEN: entry("Em aberto", "info"),
  CLOSED: entry("Encerrado"),
  MERGED: entry("Unificado"),
  RETIRED: entry("Descontinuado"),
  DEPRECATED: entry("Obsoleto"),
  PAID: entry("Pago", "success"),
  PAGO: entry("Pago", "success"),
  PAGA: entry("Paga", "success"),
  OVERDUE: entry("Em atraso", "danger"),
  VENCIDO: entry("Vencido", "danger"),
  VENCIDA: entry("Vencida", "danger"),
  ABERTA: entry("Aberta", "info"),
  SIGNED: entry("Assinado", "success"),
  ASSINADO: entry("Assinado", "success"),
  SENT: entry("Enviado", "info"),
  FAILED: entry("Falhou", "danger"),
  PROCESSING: entry("Processando", "info"),
  SUCCEEDED: entry("Concluído", "success"),
  RETRY: entry("Nova tentativa", "warning"),
  RUNNING: entry("Em execução", "info"),
  PARTIAL: entry("Parcial", "warning"),
  SETTLED: entry("Liquidado", "success"),
  REVERSED: entry("Estornado", "warning"),
  REFUNDED: entry("Reembolsado"),
  ESTIMATED: entry("Estimada", "info"),
  ELIGIBLE: entry("Elegível", "success"),
  ELEGIVEL: entry("Elegível", "success"),
  AGUARDANDO_ELEGIBILIDADE: entry("Aguardando elegibilidade", "warning"),
  AGUARDANDO_PAGAMENTO: entry("Aguardando pagamento", "warning"),
  AGUARDANDO_ASSINATURA: entry("Aguardando assinatura", "warning"),
  AWAITING_PAYMENT: entry("Aguardando pagamento", "warning"),
  AWAITING_SIGNATURE: entry("Aguardando assinatura", "warning"),
  AWAITING_DATA: entry("Aguardando dados", "warning"),
  AWAITING_CUSTOMER_DATA: entry("Aguardando dados do cliente", "warning"),
  AWAITING_FIRST_PAYMENT: entry("Aguardando primeiro pagamento", "warning"),
  PENDING_DATA: entry("Aguardando dados", "warning"),
  PENDING_SIGNATURE: entry("Aguardando assinatura", "warning"),
  PENDING_PAYMENT: entry("Aguardando pagamento", "warning"),
  WAITING_CARENCY: entry("Em carência", "warning"),
  CARENCIA: entry("Em carência", "warning"),
  PROVISIONING: entry("Em ativação", "info"),
  PROVISIONING_FAILED: entry("Falha na ativação", "danger"),
  REQUIRES_MANUAL_REVIEW: entry("Revisão manual", "warning"),
  PROPOSAL: entry("Proposta", "info"),
  CONFIRMED: entry("Confirmado", "success"),
  PARTIALLY_ACTIVE: entry("Parcialmente ativo", "info"),
  NOT_CONTRACTED: entry("Não contratado"),
  NAO_CONTRATADA: entry("Não contratado"),
  NAO_CONTRATADO: entry("Não contratado"),
  HEALTHY: entry("Saudável", "success"),
  SAUDAVEL: entry("Saudável", "success"),
  DEGRADED: entry("Instável", "warning"),
  GENERATED: entry("Gerado", "info"),
  SUPERSEDED: entry("Substituído"),
  ACKNOWLEDGED: entry("Reconhecido", "info"),
  RESOLVED: entry("Resolvido", "success"),
  IN_PROGRESS: entry("Em andamento", "warning"),
  PLANNED: entry("Prevista", "neutral"),
  ONCE: entry("Única"),
  DAILY: entry("Diária"),
  WEEKLY: entry("Semanal"),
  MONTHLY: entry("Mensal"),
  YEARLY: entry("Anual"),
  // Situação do cadastro e do cliente
  CURRENT: entry("Em dia", "success"),
  NONE: entry("Sem contrato"),
  AVAILABLE: entry("Disponível", "success"),
  NOT_STARTED: entry("Não iniciado"),
  NOT_ACTIVATED: entry("Não ativado"),
  // Plano do parceiro na plataforma
  BUSINESS_VERTICAL: entry("Vertical de negócios"),
  ASSETS_VERTICAL: entry("Vertical de patrimônio"),
  // Risco do cliente
  LOW: entry("Baixo", "success"),
  MEDIUM: entry("Médio", "warning"),
  HIGH: entry("Alto", "danger"),
  CRITICAL: entry("Crítico", "danger"),
  // Notificações e filas
  QUEUED: entry("Na fila", "warning"),
  DELIVERED: entry("Entregue", "success"),
  // Mensagens pela EVA (L20): o modo de teste nunca aparece como "Entregue".
  SIMULATED: entry("Simulado (não enviado)", "info"),
  DELIVERY_UNKNOWN: entry("Envio não confirmado", "warning"),
  SUPPRESSED: entry("Destinatário pediu para não receber"),
  IN_REVIEW: entry("Em revisão", "info"),
  WHATSAPP: entry("WhatsApp"),
  EMAIL: entry("E-mail"),
  SMS: entry("SMS"),
  INTERNAL: entry("Interna"),
  MANUAL_REVIEW: entry("Revisão manual", "warning"),
  // Importação
  CSV: entry("CSV"),
  XLSX: entry("XLSX"),
  OFX: entry("OFX"),
  REVIEW: entry("Revisar"),
  SKIP: entry("Ignorar"),
  // Entidades e tipos de documento
  CUSTOMER: entry("Cliente"),
  SUBSCRIPTION: entry("Assinatura"),
  ASSET_AGREEMENT: entry("Contrato de patrimônio"),
  VEHICLE_SALE: entry("Venda de veículo"),
  VEHICLE_RENTAL: entry("Locação de veículo"),
  PROPERTY_LEASE: entry("Locação de imóvel"),
  FUNERAL: entry("Plano funerário"),
  FUNERAL_TERM: entry("Termo funerário"),
  TELEMEDICINE: entry("Telemedicina"),
  CONTRACT: entry("Contrato"),
  // Ciclo de vida do parceiro e canal de lançamento
  TRIAL: entry("Teste", "info"),
  ONBOARDING: entry("Implantação", "info"),
  PILOT: entry("Piloto", "info"),
  BETA: entry("Beta"),
  STABLE: entry("Estável"),
};

/** Venda (veículo ou pedido). Feminino: "Venda ativa". */
const saleStatus: StatusMap = {
  DRAFT: entry("Rascunho", "warning"),
  PROPOSAL: entry("Proposta", "info"),
  AWAITING_CUSTOMER_DATA: entry("Aguardando dados do cliente", "warning"),
  AWAITING_SIGNATURE: entry("Aguardando assinatura", "warning"),
  AWAITING_PAYMENT: entry("Aguardando pagamento", "warning"),
  CONFIRMED: entry("Confirmada", "success"),
  PARTIALLY_ACTIVE: entry("Parcialmente ativa", "info"),
  ACTIVE: entry("Ativa", "success"),
  OVERDUE: entry("Em atraso", "danger"),
  SUSPENDED: entry("Suspensa", "danger"),
  COMPLETED: entry("Concluída", "success"),
  TERMINATED: entry("Encerrada"),
  EXPIRED: entry("Expirada"),
  CANCELLED: entry("Cancelada"),
  CANCELED: entry("Cancelada"),
  REJECTED: entry("Rejeitada", "danger"),
  ATIVO: entry("Ativa", "success"),
  ASSINADO: entry("Assinada", "success"),
};

/** Transferência de propriedade do veículo. */
const transferStatus: StatusMap = {
  PENDING: entry("Pendente", "warning"),
  IN_PROGRESS: entry("Em andamento", "warning"),
  COMPLETED: entry("Concluída", "success"),
  BLOCKED: entry("Bloqueada", "danger"),
};

/** Locação de imóvel ou veículo. Feminino: "Locação ativa". */
const leaseStatus: StatusMap = {
  DRAFT: entry("Rascunho", "warning"),
  AWAITING_SIGNATURE: entry("Aguardando assinatura", "warning"),
  ACTIVE: entry("Ativa", "success"),
  OVERDUE: entry("Em atraso", "danger"),
  SUSPENDED: entry("Suspensa", "danger"),
  COMPLETED: entry("Concluída", "success"),
  TERMINATED: entry("Encerrada"),
  CANCELLED: entry("Cancelada"),
  CANCELED: entry("Cancelada"),
  RENEGOTIATED: entry("Renegociada", "info"),
};

/** Parcela, recebível, fatura ou despesa. */
const installmentStatus: StatusMap = {
  PLANNED: entry("Prevista"),
  DRAFT: entry("Rascunho", "warning"),
  OPEN: entry("Em aberto", "info"),
  PARTIALLY_PAID: entry("Paga em parte", "warning"),
  PAID: entry("Paga", "success"),
  OVERDUE: entry("Em atraso", "danger"),
  CANCELLED: entry("Cancelada"),
  CANCELED: entry("Cancelada"),
  RENEGOTIATED: entry("Renegociada", "info"),
  WRITTEN_OFF: entry("Baixada"),
  REFUNDED: entry("Reembolsada"),
  EXPECTED: entry("Prevista", "info"),
  SUBMITTED: entry("Enviada", "info"),
  CONFIRMED: entry("Confirmada", "success"),
  SETTLED: entry("Liquidada", "success"),
  REVERSED: entry("Estornada", "warning"),
  FAILED: entry("Falhou", "danger"),
  PENDING: entry("Pendente", "warning"),
  PAGA: entry("Paga", "success"),
  ABERTA: entry("Aberta", "info"),
  VENCIDA: entry("Vencida", "danger"),
};

/** Contrato (documento ou acordo de cobrança). Masculino: "Contrato ativo". */
const contractStatus: StatusMap = {
  DRAFT: entry("Rascunho", "warning"),
  GENERATED: entry("Gerado", "info"),
  AWAITING_DATA: entry("Aguardando dados", "warning"),
  AWAITING_SIGNATURE: entry("Aguardando assinatura", "warning"),
  SENT: entry("Enviado para assinatura", "info"),
  PARTIALLY_SIGNED: entry("Parcialmente assinado", "info"),
  SIGNED: entry("Assinado", "success"),
  AWAITING_FIRST_PAYMENT: entry("Aguardando primeiro pagamento", "warning"),
  ACTIVE: entry("Ativo", "success"),
  OVERDUE: entry("Em atraso", "danger"),
  SUSPENDED: entry("Suspenso", "danger"),
  COMPLETED: entry("Concluído", "success"),
  TERMINATED: entry("Encerrado"),
  CANCELLED: entry("Cancelado"),
  CANCELED: entry("Cancelado"),
  EXPIRED: entry("Expirado"),
  SUPERSEDED: entry("Substituído"),
  RENEGOTIATED: entry("Renegociado", "info"),
};

/** Ativo (veículo ou imóvel) do patrimônio. */
const assetStatus: StatusMap = {
  AVAILABLE: entry("Disponível", "success"),
  RESERVED: entry("Reservado", "info"),
  SOLD: entry("Vendido", "neutral"),
  LEASED: entry("Locado", "info"),
  RENTED: entry("Locado", "info"),
  MAINTENANCE: entry("Em manutenção", "warning"),
  INACTIVE: entry("Inativo", "danger"),
};

/** Frequência de cobrança. */
const frequencyLabels: StatusMap = {
  ONCE: entry("Única", "info"),
  DAILY: entry("Diária", "info"),
  WEEKLY: entry("Semanal", "info"),
  BIWEEKLY: entry("Quinzenal", "info"),
  MONTHLY: entry("Mensal", "info"),
  YEARLY: entry("Anual", "info"),
  ANNUAL: entry("Anual", "info"),
};

/** Forma de pagamento da venda e meio de cobrança. */
const paymentMethodLabels: StatusMap = {
  CASH: entry("À vista", "success"),
  INSTALLMENT: entry("Parcelada", "info"),
  PIX: entry("Pix", "info"),
  BOLETO: entry("Boleto", "info"),
  CREDIT_CARD: entry("Cartão de crédito", "info"),
  DEBIT_CARD: entry("Cartão de débito", "info"),
  UNDEFINED: entry("A definir"),
};

/** Tipo de ativo e de operação sobre o ativo. */
const assetTypeLabels: StatusMap = {
  VEHICLE: entry("Veículo", "info"),
  PROPERTY: entry("Imóvel", "info"),
  VEHICLE_SALE: entry("Venda de veículo", "info"),
  VEHICLE_RENTAL: entry("Locação de veículo", "info"),
  PROPERTY_LEASE: entry("Locação de imóvel", "info"),
};

/** Modelo de cobrança de um acordo (billing_agreements.agreement_kind). */
const agreementKindLabels: StatusMap = {
  ONE_TIME: entry("Pagamento único", "info"),
  FIXED_INSTALLMENTS: entry("Parcelas fixas", "info"),
  RECURRING: entry("Recorrente", "info"),
  HYBRID: entry("Híbrido", "info"),
  USAGE_BASED: entry("Por uso", "info"),
};

/** Categoria da despesa de um ativo. */
const expenseCategoryLabels: StatusMap = {
  MAINTENANCE: entry("Manutenção"),
  INSURANCE: entry("Seguro"),
  TAX: entry("Imposto"),
  LICENSING: entry("Licenciamento"),
  CONDOMINIUM: entry("Condomínio"),
  PROPERTY_TAX: entry("IPTU"),
  UTILITY: entry("Contas de consumo"),
  REPAIR: entry("Reparo"),
  FINE: entry("Multa"),
  OTHER: entry("Outras"),
};

/** Origem de um acordo ou venda. */
const originLabels: StatusMap = {
  SUBSCRIPTION: entry("Assinatura", "info"),
  ASSET_AGREEMENT: entry("Patrimônio", "info"),
  ORDER: entry("Pedido", "info"),
  MANUAL: entry("Manual"),
  MIGRATION: entry("Migração"),
  IMPORT: entry("Importação"),
  EVA: entry("EVA", "info"),
  PUBLIC_ONBOARDING: entry("Cadastro público", "info"),
};

export type StatusDomain =
  | "general"
  | "sale"
  | "transfer"
  | "lease"
  | "installment"
  | "contract"
  | "asset"
  | "frequency"
  | "paymentMethod"
  | "assetType"
  | "agreementKind"
  | "expenseCategory"
  | "origin";

const domainMaps: Readonly<Record<StatusDomain, StatusMap>> = {
  general: generalStatus,
  sale: saleStatus,
  transfer: transferStatus,
  lease: leaseStatus,
  installment: installmentStatus,
  contract: contractStatus,
  asset: assetStatus,
  frequency: frequencyLabels,
  paymentMethod: paymentMethodLabels,
  assetType: assetTypeLabels,
  agreementKind: agreementKindLabels,
  expenseCategory: expenseCategoryLabels,
  origin: originLabels,
};

/** Rótulo e tom de um código em um domínio, com fallback para o mapa geral e para texto legível. */
export function statusLabel(domain: StatusDomain, code: string | null | undefined): StatusLabel {
  const key = normalizeStatusCode(code);
  if (!key) return { label: "—", tone: "neutral" };
  return (
    domainMaps[domain][key] ??
    generalStatus[key] ?? { label: humanizeStatusCode(code), tone: "neutral" }
  );
}

export const saleStatusLabel = (code: string | null | undefined) => statusLabel("sale", code);
export const transferStatusLabel = (code: string | null | undefined) =>
  statusLabel("transfer", code);
export const leaseStatusLabel = (code: string | null | undefined) => statusLabel("lease", code);
export const installmentStatusLabel = (code: string | null | undefined) =>
  statusLabel("installment", code);
export const contractStatusLabel = (code: string | null | undefined) =>
  statusLabel("contract", code);
export const assetStatusLabel = (code: string | null | undefined) => statusLabel("asset", code);
export const frequencyLabel = (code: string | null | undefined) => statusLabel("frequency", code);
export const paymentMethodLabel = (code: string | null | undefined) =>
  statusLabel("paymentMethod", code);
export const assetTypeLabel = (code: string | null | undefined) => statusLabel("assetType", code);
export const agreementKindLabel = (code: string | null | undefined) =>
  statusLabel("agreementKind", code);
export const expenseCategoryLabel = (code: string | null | undefined) =>
  statusLabel("expenseCategory", code);
export const originLabel = (code: string | null | undefined) => statusLabel("origin", code);
export const generalStatusLabel = (code: string | null | undefined) => statusLabel("general", code);

// ---------------------------------------------------------------------------
// Módulos, planos e integrações (Configurações e Integrações)
// ---------------------------------------------------------------------------

/**
 * Nome em português de cada módulo da plataforma (`PlatformModule`). Os nomes
 * que a tela de Configurações já usava (Cruzeiro Life) foram mantidos.
 */
const moduleLabels: Readonly<Record<string, string>> = {
  dashboard: "Início",
  customers: "Clientes",
  sales: "Vendas",
  sellers: "Equipe comercial",
  catalog: "Produtos",
  contracts: "Contratos",
  billing: "Financeiro",
  split: "Divisão de pagamentos",
  commissions: "Comissões",
  telemedicine: "Telemedicina",
  funeral_assistance: "Assistência",
  assets: "Patrimônio",
  vehicle_sales: "Venda de veículos",
  property_leases: "Locação de imóveis",
  vehicle_rentals: "Locação de veículos",
  asset_expenses: "Despesas dos ativos",
  receivable_schedules: "Recebíveis",
  public_payment_portal: "Segunda via",
  client_portal: "Portal do cliente",
  public_onboarding: "Autocadastro",
  integrations: "Integrações",
  imports: "Importações",
  reports: "Relatórios",
  audit: "Auditoria",
  settings: "Configurações",
  customer_360: "Customer 360",
  custom_fields: "Campos personalizados",
  workflow_engine: "Workflows",
  notifications: "Notificações",
  document_builder: "Documentos",
  universal_importer: "Importador universal",
  support_console: "Console de suporte",
  saas_metering: "Medição de uso",
  universal_billing: "Faturamento universal",
  software_contracts: "Contratos de software",
  "juridico.clientes": "Jurídico — clientes e casos",
  "juridico.honorarios": "Jurídico — honorários",
};

/** Rótulo de um módulo; código desconhecido vira texto legível. */
export function moduleLabel(code: string | null | undefined): string {
  const key = String(code ?? "").trim();
  return moduleLabels[key] ?? humanizeStatusCode(key);
}

const planLabels: Readonly<Record<string, string>> = {
  BUSINESS_ASSETS: "Patrimônio e recebíveis",
  BUSINESS_VERTICAL: "Vertical de benefícios",
  FLOW_MODULAR: "EVA Flow modular",
  PILOT: "Piloto",
};

/** Nome comercial do plano (`product.planCode`). */
export function planLabel(code: string | null | undefined): string {
  const key = normalizeStatusCode(code);
  return planLabels[key] ?? humanizeStatusCode(code);
}

const integrationModeLabels: StatusMap = {
  FAKE: entry("Simulado", "info"),
  MOCK: entry("Simulado", "info"),
  SIMULADO: entry("Simulado", "info"),
  SANDBOX: entry("Homologação", "warning"),
  HOMOLOGATION: entry("Homologação", "warning"),
  HOMOLOGACAO: entry("Homologação", "warning"),
  STAGING: entry("Homologação", "warning"),
  TEST: entry("Homologação", "warning"),
  LIVE: entry("Produção", "success"),
  PRODUCTION: entry("Produção", "success"),
  PRODUCAO: entry("Produção", "success"),
};

/** Modo de uma integração: FAKE → Simulado, SANDBOX → Homologação, LIVE → Produção. */
export function integrationModeLabel(code: string | null | undefined): StatusLabel {
  const key = normalizeStatusCode(code);
  if (!key) return { label: "—", tone: "neutral" };
  return integrationModeLabels[key] ?? { label: humanizeStatusCode(code), tone: "neutral" };
}

const integrationProviderLabels: Readonly<Record<string, string>> = {
  EVA: "EVA",
  ASAAS: "Asaas",
  MANUAL: "Manual (sem gateway)",
  MOBIMEDICAL: "MobiMedical",
  ASSINATURA: "Assinatura eletrônica",
  SIGNATURE: "Assinatura eletrônica",
};

/** Nome do provedor de integração com grafia de título (ASAAS → Asaas). */
export function integrationProviderLabel(code: string | null | undefined): string {
  const key = normalizeStatusCode(code);
  return integrationProviderLabels[key] ?? humanizeStatusCode(code);
}
