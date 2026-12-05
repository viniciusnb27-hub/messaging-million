import { rawRpc } from "@/integrations/supabase/rpc";

/** Registro central cliente × produto × instância (eva_product_registry_20261021). */
export type RegistryProduct = {
  id: string;
  code: string;
  name: string;
  status: "planned" | "active" | "suspended" | "retired";
  launchMode: string;
  salesEnabled: boolean;
  billingEnabled: boolean;
  registryEnabled: boolean;
  aliases: string[];
};

export type RegistryTenantStatus = "pilot" | "active" | "suspended" | "closed";

export type RegistryTenant = {
  id: string;
  productId: string;
  productCode: string;
  productName: string;
  operatorEmpresaId: string;
  clientEmpresaId: string;
  clientEmpresaName: string;
  slug: string;
  displayName: string;
  status: RegistryTenantStatus;
  enabled: boolean;
  externalKind: string | null;
  externalRef: string | null;
  branding: Record<string, unknown>;
  version: number;
  updatedAt: string;
  domains: { hostname: string; type: string; primary: boolean; verification: string }[];
  modules: { code: string; enabled: boolean; source: string; limits: Record<string, unknown> }[];
  financeCustomerId?: string | null;
  clientLeadId?: string | null;
};

export type RegistrySnapshot = { products: RegistryProduct[]; tenants: RegistryTenant[] };

export type RegistryEvent = {
  id: string;
  type: string;
  reason: string;
  actorUserId: string | null;
  occurredAt: string;
};

export type SupportSession = {
  id: string;
  tenantId: string;
  productCode: string;
  supportUserId: string;
  scope: "read" | "operate";
  status: "requested" | "active" | "expired" | "ended" | "rejected";
  reason: string;
  ticketRef: string | null;
  durationMinutes: number;
  requestedAt: string;
  startedAt: string | null;
  expiresAt: string | null;
};

async function call<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await rawRpc(name, args);
  if (error) throw error;
  return data as T;
}

export const fetchRegistry = (operatorEmpresaId: string) =>
  call<RegistrySnapshot>("eva_product_registry_list", { p_operator_empresa_id: operatorEmpresaId });

export const createTenant = (operatorEmpresaId: string, payload: NewTenantInput, reason: string) =>
  call<RegistryTenant>("eva_product_tenant_upsert", {
    p_operator_empresa_id: operatorEmpresaId,
    p_tenant_id: null,
    p_payload: payload,
    p_reason: reason,
  });

export const updateTenantStatus = (
  operatorEmpresaId: string,
  tenantId: string,
  status: RegistryTenantStatus,
  reason: string,
) =>
  call<RegistryTenant>("eva_product_tenant_upsert", {
    p_operator_empresa_id: operatorEmpresaId,
    p_tenant_id: tenantId,
    p_payload: { status },
    p_reason: reason,
  });

export const setTenantEnabled = (tenantId: string, enabled: boolean, reason: string) =>
  call<RegistryTenant>("eva_product_tenant_set_enabled", {
    p_tenant_id: tenantId,
    p_enabled: enabled,
    p_reason: reason,
  });

export const setProductSwitch = (productCode: string, enabled: boolean, reason: string) =>
  call<unknown>("eva_product_switch_set", {
    p_product_code: productCode,
    p_enabled: enabled,
    p_reason: reason,
  });

export const fetchTenantHistory = (tenantId: string) =>
  call<RegistryEvent[]>("eva_product_tenant_history", { p_tenant_id: tenantId, p_limit: 30 });

export const fetchSupportSessions = (tenantId: string) =>
  call<SupportSession[]>("eva_product_support_sessions", { p_tenant_id: tenantId, p_limit: 20 });

export const startSupport = (
  tenantId: string,
  scope: SupportSession["scope"],
  reason: string,
  minutes: number,
) =>
  call<SupportSession>("eva_product_support_start", {
    p_tenant_id: tenantId,
    p_scope: scope,
    p_reason: reason,
    p_minutes: minutes,
    p_ticket_ref: null,
  });

export const endSupport = (sessionId: string, reason: string) =>
  call<SupportSession>("eva_product_support_end", { p_session_id: sessionId, p_reason: reason });

export type NewTenantInput = {
  productCode: string;
  clientEmpresaId: string;
  slug: string;
  displayName: string;
  externalKind?: string;
  externalRef?: string;
};

export const TENANT_STATUS_LABEL: Record<RegistryTenantStatus, string> = {
  pilot: "Piloto",
  active: "Ativo",
  suspended: "Suspenso",
  closed: "Encerrado",
};

export const SUPPORT_STATUS_LABEL: Record<SupportSession["status"], string> = {
  requested: "Aguardando o cliente",
  active: "Em andamento",
  expired: "Vencida",
  ended: "Encerrada",
  rejected: "Recusada",
};

/** Mesma regra do banco: minúsculas, números e hífen. */
export function slugify(value: string) {
  return value
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 80);
}

/** Erros que o formulário mostra antes de chamar o banco (o banco confere de novo). */
export function validateNewTenant(input: NewTenantInput, reason: string): string[] {
  const errors: string[] = [];
  if (!input.productCode) errors.push("Escolha o produto.");
  if (!input.clientEmpresaId) errors.push("Escolha a empresa cliente.");
  if (input.displayName.trim().length < 2) errors.push("Informe o nome da instância.");
  if (!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(input.slug)) errors.push("Endereço curto inválido.");
  if (Boolean(input.externalKind?.trim()) !== Boolean(input.externalRef?.trim()))
    errors.push("Tipo e código da instância no produto vão juntos.");
  if (reason.trim().length < 3) errors.push("Informe o motivo.");
  return errors;
}

/** Abre para o cliente só quando produto, instância e status permitem. */
export function tenantOpensForClient(tenant: RegistryTenant, product?: RegistryProduct) {
  return (
    Boolean(product?.registryEnabled) &&
    tenant.enabled &&
    (tenant.status === "pilot" || tenant.status === "active")
  );
}
