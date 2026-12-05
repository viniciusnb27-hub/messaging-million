import { env } from "./env";
import { supabase } from "./supabase";

/**
 * Provisionamento self-service de cliente (trem eva_trem_gf_20261103). Só platform admin
 * (PLATFORM_OWNER/PLATFORM_ADMIN) chama; o banco confere o papel em cada RPC e todo
 * cliente nasce desligado. Contrato: products/super-gestor/docs/CONTRATO-TENANT-RUNTIME.md.
 * No modo demonstração tudo fica só na memória da aba.
 */

export type Vertical = "patrimonio" | "luto" | "juridico";
export type DomainKind = "APP" | "PORTAL" | "ONBOARDING" | "PAYMENT_PORTAL";

export interface VerticalTemplate {
  label: string;
  verticalTemplateCode: string;
  modules: string[];
}

export interface PlatformTenantDomain {
  hostname: string;
  kind: DomainKind;
  primary: boolean;
  verification: string;
}

export interface PlatformTenant {
  tenantId: string;
  slug: string;
  displayName: string;
  vertical: string;
  status: string;
  enabled: boolean;
  open: boolean;
  provisionedAt: string | null;
  domains: PlatformTenantDomain[];
  modulesEnabled: number;
  ownerInvite: {
    email: string;
    expiresAt: string;
    state: "PENDING" | "EXPIRED" | "ACCEPTED" | "REVOKED";
  } | null;
}

export interface ProvisionForm {
  vertical: Vertical;
  slug: string;
  displayName: string;
  legalName: string;
  taxId: string;
  brandName: string;
  logoUrl: string;
  primaryColor: string;
  secondaryColor: string;
  supportEmail: string;
  supportWhatsapp: string;
  modules: string[];
  hostname: string;
  ownerEmail: string;
  reason: string;
}

export const verticalLabels: Record<Vertical, string> = {
  patrimonio: "Patrimônio e recebíveis",
  luto: "Planos funerários e benefícios",
  juridico: "Escritório de advocacia (em preparação)",
};

export const domainKindLabels: Record<DomainKind, string> = {
  APP: "Painel",
  PORTAL: "Portal do cliente",
  ONBOARDING: "Cadastro",
  PAYMENT_PORTAL: "Segunda via",
};

export const inviteStateLabels: Record<
  NonNullable<PlatformTenant["ownerInvite"]>["state"],
  string
> = {
  PENDING: "Convite pendente",
  EXPIRED: "Convite expirado",
  ACCEPTED: "Dono com acesso",
  REVOKED: "Convite cancelado",
};

const SLUG_RE = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const HOST_RE = /^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;
const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;
const COLOR_RE = /^#[0-9A-Fa-f]{6}$/;

export function slugify(value: string): string {
  return value
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 60);
}

export function normalizeHostname(value: string): string {
  return value
    .trim()
    .toLowerCase()
    .replace(/^https?:\/\//, "")
    .replace(/[/:].*$/, "")
    .replace(/\.$/, "");
}

/** Erros por campo, na mesma regra que o banco aplica. Vazio = pode enviar. */
export function validateProvisionForm(
  form: ProvisionForm,
): Partial<Record<keyof ProvisionForm, string>> {
  const errors: Partial<Record<keyof ProvisionForm, string>> = {};
  if (!SLUG_RE.test(form.slug) || form.slug.length > 60) {
    errors.slug = "Use letras minúsculas, números e hífen.";
  }
  if (form.displayName.trim().length < 2) errors.displayName = "Informe o nome do cliente.";
  if (form.legalName.trim().length < 2) errors.legalName = "Informe a razão social.";
  const taxDigits = form.taxId.replace(/\D/g, "");
  if (taxDigits && taxDigits.length !== 11 && taxDigits.length !== 14) {
    errors.taxId = "CPF com 11 ou CNPJ com 14 dígitos.";
  }
  if (!COLOR_RE.test(form.primaryColor)) errors.primaryColor = "Cor no formato #RRGGBB.";
  if (!COLOR_RE.test(form.secondaryColor)) errors.secondaryColor = "Cor no formato #RRGGBB.";
  if (form.logoUrl && !form.logoUrl.startsWith("https://")) errors.logoUrl = "Endereço https://.";
  if (form.supportEmail && !EMAIL_RE.test(form.supportEmail))
    errors.supportEmail = "E-mail inválido.";
  const whatsapp = form.supportWhatsapp.replace(/[^0-9+]/g, "");
  if (whatsapp && !/^\+?[0-9]{10,15}$/.test(whatsapp)) errors.supportWhatsapp = "DDD e número.";
  const host = normalizeHostname(form.hostname);
  if (host && !HOST_RE.test(host)) errors.hostname = "Domínio inválido.";
  if (form.ownerEmail && !EMAIL_RE.test(form.ownerEmail)) errors.ownerEmail = "E-mail inválido.";
  if (form.reason.trim().length < 3) errors.reason = "Diga o motivo (fica na auditoria).";
  return errors;
}

export function buildProvisionPayload(form: ProvisionForm): Record<string, unknown> {
  const host = normalizeHostname(form.hostname);
  const whatsapp = form.supportWhatsapp.replace(/[^0-9+]/g, "");
  return {
    vertical: form.vertical,
    slug: form.slug,
    displayName: form.displayName.trim(),
    reason: form.reason.trim(),
    legal: {
      legalName: form.legalName.trim(),
      tradeName: form.displayName.trim(),
      ...(form.taxId.trim() ? { taxId: form.taxId.replace(/\D/g, "") } : {}),
    },
    brand: {
      name: form.brandName.trim() || form.displayName.trim(),
      shortName: form.displayName.trim(),
      ...(form.logoUrl.trim() ? { logoUrl: form.logoUrl.trim() } : {}),
      primaryColor: form.primaryColor,
      secondaryColor: form.secondaryColor,
    },
    support: {
      ...(form.supportEmail.trim() ? { email: form.supportEmail.trim().toLowerCase() } : {}),
      ...(whatsapp ? { whatsapp } : {}),
    },
    modules: form.modules,
    domains: host ? [{ hostname: host, kind: "APP", primary: true }] : [],
    ...(form.ownerEmail.trim()
      ? { owner: { email: form.ownerEmail.trim().toLowerCase(), expiresInDays: 7 } }
      : {}),
  };
}

// ---------------------------------------------------------------------------
// Demonstração (memória da aba)
// ---------------------------------------------------------------------------
const demoTemplates: Record<Vertical, VerticalTemplate> = {
  patrimonio: {
    label: verticalLabels.patrimonio,
    verticalTemplateCode: "ASSET_RECEIVABLES_V1",
    modules: [
      "dashboard",
      "customers",
      "contracts",
      "billing",
      "assets",
      "receivable_schedules",
      "reports",
    ],
  },
  luto: {
    label: verticalLabels.luto,
    verticalTemplateCode: "FUNERAL_TELEMEDICINE_V1",
    modules: ["dashboard", "customers", "sales", "sellers", "contracts", "billing", "telemedicine"],
  },
  juridico: {
    label: verticalLabels.juridico,
    verticalTemplateCode: "LEGAL_SERVICES_V1",
    modules: ["dashboard", "customers", "contracts", "billing", "document_builder"],
  },
};

let demoTenants: PlatformTenant[] = [
  {
    tenantId: "demo-celomar",
    slug: "celomar-patrimonio",
    displayName: "Celomar Automóveis",
    vertical: "patrimonio",
    status: "ACTIVE",
    enabled: false,
    open: false,
    provisionedAt: new Date("2026-10-23T12:00:00-03:00").toISOString(),
    domains: [
      {
        hostname: "gestao.celomarautomoveis.com",
        kind: "APP",
        primary: true,
        verification: "PENDING",
      },
    ],
    modulesEnabled: 20,
    ownerInvite: {
      email: "dono@celomar.demo",
      expiresAt: new Date("2026-10-25T12:00:00-03:00").toISOString(),
      state: "EXPIRED",
    },
  },
];

function rpcError(error: unknown): Error {
  const message = (error as { message?: string } | null)?.message ?? "Falha na operação.";
  const map: Record<string, string> = {
    platform_admin_required: "Só administrador da plataforma Yatta pode fazer isso.",
    "tenant slug already exists": "Já existe cliente com esse identificador.",
    "domain already in use": "Esse domínio já pertence a outro cliente.",
    eva_product_tenant_closed: "Instância encerrada não pode ser ligada.",
    "owner email required": "Informe o e-mail do dono.",
  };
  return new Error(map[message] ?? message);
}

async function rpc<T>(name: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = (await supabase.rpc(name, args)) as { data: unknown; error: unknown };
  if (error) throw rpcError(error);
  return data as T;
}

// ---------------------------------------------------------------------------
// API
// ---------------------------------------------------------------------------
export async function fetchVerticalTemplates(): Promise<Record<Vertical, VerticalTemplate>> {
  if (env.useMocks) return demoTemplates;
  return rpc<Record<Vertical, VerticalTemplate>>("platform_vertical_templates", {});
}

export async function fetchPlatformTenants(): Promise<PlatformTenant[]> {
  if (env.useMocks) return demoTenants.map((tenant) => ({ ...tenant }));
  return (await rpc<PlatformTenant[] | null>("platform_list_tenants", {})) ?? [];
}

export async function provisionTenant(
  form: ProvisionForm,
): Promise<{ tenantId: string; tenantSlug: string }> {
  const payload = buildProvisionPayload(form);
  if (env.useMocks) {
    if (demoTenants.some((tenant) => tenant.slug === form.slug)) {
      throw new Error("Já existe cliente com esse identificador.");
    }
    const host = normalizeHostname(form.hostname);
    const tenant: PlatformTenant = {
      tenantId: `demo-${form.slug}`,
      slug: form.slug,
      displayName: form.displayName.trim(),
      vertical: form.vertical,
      status: "ACTIVE",
      enabled: false,
      open: false,
      provisionedAt: new Date().toISOString(),
      domains: host
        ? [{ hostname: host, kind: "APP", primary: true, verification: "PENDING" }]
        : [],
      modulesEnabled: form.modules.length,
      ownerInvite: form.ownerEmail
        ? {
            email: form.ownerEmail.trim().toLowerCase(),
            expiresAt: new Date(Date.now() + 7 * 86_400_000).toISOString(),
            state: "PENDING",
          }
        : null,
    };
    demoTenants = [...demoTenants, tenant];
    return { tenantId: tenant.tenantId, tenantSlug: tenant.slug };
  }
  return rpc("platform_provision_tenant", { payload });
}

function updateDemo(tenantId: string, change: (tenant: PlatformTenant) => PlatformTenant) {
  demoTenants = demoTenants.map((tenant) =>
    tenant.tenantId === tenantId ? change(tenant) : tenant,
  );
}

export async function setTenantEnabled(
  tenantId: string,
  enabled: boolean,
  reason: string,
): Promise<void> {
  if (env.useMocks) {
    updateDemo(tenantId, (tenant) => ({ ...tenant, enabled, open: false }));
    return;
  }
  await rpc("platform_set_tenant_enabled", {
    p_tenant_id: tenantId,
    p_enabled: enabled,
    p_reason: reason,
  });
}

export async function setTenantDomain(
  tenantId: string,
  hostname: string,
  kind: DomainKind,
  remove = false,
): Promise<void> {
  const host = normalizeHostname(hostname);
  if (env.useMocks) {
    updateDemo(tenantId, (tenant) => ({
      ...tenant,
      domains: remove
        ? tenant.domains.filter((domain) => domain.hostname !== host)
        : [
            ...tenant.domains.filter((domain) => domain.hostname !== host),
            { hostname: host, kind, primary: true, verification: "PENDING" },
          ],
    }));
    return;
  }
  await rpc("platform_set_tenant_domain", {
    p_tenant_id: tenantId,
    p_hostname: host,
    p_kind: kind,
    p_primary: true,
    p_remove: remove,
  });
}

export async function resendOwnerInvite(tenantId: string, email?: string): Promise<void> {
  if (env.useMocks) {
    updateDemo(tenantId, (tenant) => ({
      ...tenant,
      ownerInvite: {
        email: email?.trim().toLowerCase() || tenant.ownerInvite?.email || "dono@cliente.demo",
        expiresAt: new Date(Date.now() + 7 * 86_400_000).toISOString(),
        state: "PENDING",
      },
    }));
    return;
  }
  await rpc("platform_resend_owner_invite", {
    p_tenant_id: tenantId,
    p_email: email?.trim() ? email.trim() : null,
    p_expires_in_days: 7,
  });
}
