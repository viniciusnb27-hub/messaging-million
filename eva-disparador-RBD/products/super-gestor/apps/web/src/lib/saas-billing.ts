import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Cobrança SaaS da Yatta (trem GestorFlow multi-cliente).
 *
 * Lê o resumo `gestor.saas_billing_overview`: a equipe da plataforma vê todos os
 * tenants; o parceiro vê só o próprio. O cálculo da fatura fica no banco
 * (gestor_private.saas_generate_invoice); aqui só formatamos. Preço vazio quer
 * dizer "o dono ainda não definiu": nunca mostramos um valor no lugar.
 */

export interface SaasPlanSummary {
  id: string;
  code: string;
  name: string;
  billingCycle: string;
  basePriceCents: number | null;
}

export interface SaasUsageLine {
  metricKey: string;
  name: string;
  unit: string;
  quantity: number;
  billable: boolean;
}

export interface SaasInvoiceLine {
  id: string;
  number: string;
  competence: string | null;
  dueDate: string;
  status: string;
  totalCents: number;
  emissionStatus: string;
}

export interface SaasTenantSummary {
  tenantId: string;
  organizationId: string;
  name: string;
  slug: string;
  status: string;
  plan: SaasPlanSummary | null;
  subscription: { status: string; startsAt: string } | null;
  usage: SaasUsageLine[];
  invoices: SaasInvoiceLine[];
}

export interface SaasBillingOverview {
  scope: "PLATFORM" | "TENANT";
  billingEnabled: boolean;
  jobEnabled: boolean | null;
  plans: SaasPlanSummary[];
  tenants: SaasTenantSummary[];
}

export const SAAS_BILLING_OVERVIEW_RPC = "saas_billing_overview";

const money = new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" });

/** Centavos em reais (R$ 1.234,56); preço vazio vira "A definir". */
export function formatPriceCents(cents: number | null | undefined): string {
  if (cents === null || cents === undefined) return "A definir";
  return money.format(cents / 100);
}

/** "2026-10" -> "10/2026". */
export function formatCompetence(competence: string | null): string {
  if (!competence || !/^\d{4}-\d{2}$/.test(competence)) return "-";
  const [year, month] = competence.split("-");
  return `${month}/${year}`;
}

/** "2026-11-10" -> "10/11/2026". */
export function formatDate(value: string | null | undefined): string {
  if (!value || !/^\d{4}-\d{2}-\d{2}/.test(value)) return "-";
  const [year, month, day] = value.slice(0, 10).split("-");
  return `${day}/${month}/${year}`;
}

export const invoiceStatusLabels: Record<string, string> = {
  DRAFT: "Rascunho",
  OPEN: "Em aberto",
  PAID: "Paga",
  OVERDUE: "Vencida",
  CANCELLED: "Cancelada",
  REFUNDED: "Estornada",
};

export const emissionStatusLabels: Record<string, string> = {
  PENDING: "Aguardando emissão",
  EMITTED: "Emitida no Asaas",
  FAILED: "Falha na emissão",
  SKIPPED: "Sem valor a emitir",
};

function asArray<T>(value: unknown): T[] {
  return Array.isArray(value) ? (value as T[]) : [];
}

/** Defaults defensivos: leitura incompleta não derruba a tela. */
export function mapSaasBillingOverview(value: unknown): SaasBillingOverview {
  const data = value && typeof value === "object" ? (value as Record<string, unknown>) : {};
  return {
    scope: data.scope === "PLATFORM" ? "PLATFORM" : "TENANT",
    billingEnabled: data.billingEnabled === true,
    jobEnabled: typeof data.jobEnabled === "boolean" ? data.jobEnabled : null,
    plans: asArray<SaasPlanSummary>(data.plans),
    tenants: asArray<SaasTenantSummary>(data.tenants).map((tenant) => ({
      ...tenant,
      usage: asArray<SaasUsageLine>(tenant.usage),
      invoices: asArray<SaasInvoiceLine>(tenant.invoices),
    })),
  };
}

const demoOverview: SaasBillingOverview = {
  scope: "PLATFORM",
  billingEnabled: false,
  jobEnabled: false,
  plans: [
    {
      id: "demo-plan",
      code: "FLOW_MODULAR",
      name: "Yatta Flow Modular",
      billingCycle: "CUSTOM",
      basePriceCents: null,
    },
  ],
  tenants: [
    {
      tenantId: "demo-tenant",
      organizationId: "demo-org",
      name: "Parceiro de demonstração",
      slug: "demo",
      status: "PILOT",
      plan: {
        id: "demo-plan",
        code: "FLOW_MODULAR",
        name: "Yatta Flow Modular",
        billingCycle: "CUSTOM",
        basePriceCents: null,
      },
      subscription: { status: "TRIAL", startsAt: "2026-11-01" },
      usage: [
        {
          metricKey: "active_users",
          name: "Usuários ativos",
          unit: "usuário",
          quantity: 4,
          billable: true,
        },
      ],
      invoices: [],
    },
  ],
};

export async function fetchSaasBillingOverview(): Promise<SaasBillingOverview> {
  if (env.useMocks) return demoOverview;
  const response: { data: unknown; error: unknown } = await supabase.rpc(
    SAAS_BILLING_OVERVIEW_RPC,
    {
      input: {},
    },
  );
  const { data, error } = response;
  if (error) throw new Error("Não foi possível carregar a cobrança SaaS.");
  return mapSaasBillingOverview(data);
}
