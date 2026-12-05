// Configuração pública do tenant (frente L8).
//
// A função tenant-runtime não exige login: devolve só o que a tela precisa
// antes do login e que já é público (marca, cores, módulos, domínios,
// contato de suporte, opções do portal de segunda via). Fica de fora:
// administrador inicial, CNPJ, razão social, notas de negócio, metadata
// interna, ids internos e o modo real das integrações.
//
// A saída continua válida para parseTenantConfig (packages/tenant-config):
// - organization.legalName vira o nome fantasia (mesma regra do bundle em
//   apps/web/src/config/tenant-bundle.ts);
// - integrations leva só "enabled"; o schema exige "mode", então vai sempre
//   PUBLIC_INTEGRATION_MODE. O modo real fica em integration_connections e só
//   aparece na tela autenticada;
// - businessConfig leva só as aprovações (sim/não), sem as notas.
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { jsonResponse, requestId } from "../_shared/gestor/http.ts";

/** Chaves de metadata lidas pela tela; igual a PUBLIC_METADATA_KEYS do bundle. */
export const PUBLIC_METADATA_KEYS = [
  "chargeTermsDefaults",
  "moduleSelection",
  "profileType",
  "focus",
];
export const PUBLIC_INTEGRATION_MODE = "FAKE";
const INTEGRATION_KEYS = ["eva", "manual", "asaas", "mobimedical", "signature"];
const BUSINESS_FLAGS = [
  "productionSalesBlocked",
  "pricingApproved",
  "splitApproved",
  "commissionApproved",
  "legalDocumentsApproved",
  "migrationApproved",
];

type Json = Record<string, unknown>;

function isRecord(value: unknown): value is Json {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function pick(source: unknown, keys: string[]): Json {
  if (!isRecord(source)) return {};
  return Object.fromEntries(
    keys.filter((key) => source[key] !== undefined).map((key) => [key, source[key]]),
  );
}

export function publicTenantConfig(config: unknown): Json {
  const source = isRecord(config) ? config : {};
  const organization = isRecord(source.organization) ? source.organization : {};
  const tradeName =
    typeof organization.tradeName === "string" && organization.tradeName.length > 0
      ? organization.tradeName
      : "Organização";

  const integrations = isRecord(source.integrations) ? source.integrations : {};
  const publicIntegrations = Object.fromEntries(
    INTEGRATION_KEYS.filter((key) => isRecord(integrations[key])).map((key) => [
      key,
      {
        mode: PUBLIC_INTEGRATION_MODE,
        enabled: (integrations[key] as Json).enabled === true,
      },
    ]),
  );

  const metadata = isRecord(source.metadata) ? source.metadata : {};
  const result: Json = {
    schemaVersion: source.schemaVersion,
    slug: source.slug,
    product: pick(source.product, [
      "code",
      "planCode",
      "verticalTemplateCode",
      "releaseChannel",
      "commercialProductCode",
      "commercialProductName",
    ]),
    organization: {
      ...pick(organization, ["timezone", "locale", "currency"]),
      tradeName,
      legalName: tradeName.length >= 3 ? tradeName : `${tradeName} —`,
    },
    units: Array.isArray(source.units)
      ? source.units.map((unit) => pick(unit, ["code", "name", "timezone"]))
      : [],
    branding: pick(source.branding, [
      "productName",
      "shortName",
      "logoUrl",
      "faviconUrl",
      "primaryColor",
      "secondaryColor",
      "accentColor",
      "backgroundColor",
      "supportEmail",
      "supportPhone",
    ]),
    domains: Array.isArray(source.domains)
      ? source.domains.map((domain) => pick(domain, ["hostname", "kind", "primary"]))
      : [],
    modules: Array.isArray(source.modules) ? source.modules : [],
    integrations: publicIntegrations,
    businessConfig: { ...pick(source.businessConfig, BUSINESS_FLAGS), notes: [] },
    metadata: pick(metadata, PUBLIC_METADATA_KEYS),
  };
  if (isRecord(source.payments)) result.payments = pick(source.payments, ["gateway"]);
  if (isRecord(source.publicPaymentPortal)) {
    result.publicPaymentPortal = pick(source.publicPaymentPortal, [
      "enabled",
      "requireOtp",
      "lookupIdentifiers",
      "allowedMethods",
      "tokenMinutes",
      "maxAttempts",
    ]);
  }
  return result;
}

const HOSTNAME_PATTERN = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$/;
const SLUG_PATTERN = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

/** Hostname em minúsculas, sem porta; null se inválido. */
export function normalizeHostname(value: string | null | undefined): string | null {
  if (!value) return null;
  let host = value.trim().toLowerCase();
  if (host.includes("://")) {
    try {
      host = new URL(host).hostname;
    } catch {
      return null;
    }
  }
  host = host.replace(/:\d+$/, "").replace(/\.$/, "");
  return host.length <= 253 && HOSTNAME_PATTERN.test(host) ? host : null;
}

/**
 * Domínio de quem chama: o Origin do navegador quando existe (o navegador não
 * deixa a página trocar), senão o parâmetro hostname.
 */
export function requestHostname(request: Request, url: URL): string | null {
  return (
    normalizeHostname(request.headers.get("origin")) ??
    normalizeHostname(url.searchParams.get("hostname"))
  );
}

export function tenantHasHostname(config: unknown, hostname: string): boolean {
  if (!isRecord(config) || !Array.isArray(config.domains)) return false;
  return config.domains.some(
    (domain) => isRecord(domain) && normalizeHostname(String(domain.hostname ?? "")) === hostname,
  );
}

export type TenantRow = { slug: string; config: unknown };

export type TenantRuntimeDependencies = {
  /** Tenants ACTIVE que podem ter o domínio (o filtro final é feito aqui). */
  findActiveTenantsByHostname: (hostname: string) => Promise<TenantRow[]>;
  findActiveTenantBySlug: (slug: string) => Promise<TenantRow | null>;
};

export function createTenantRuntimeHandler(dependencies: TenantRuntimeDependencies) {
  return async (request: Request): Promise<Response> => {
    const id = requestId(request);
    if (request.method === "OPTIONS") return jsonResponse({}, 204);
    if (request.method !== "GET") return jsonResponse({ error: "method_not_allowed" }, 405);

    try {
      const url = new URL(request.url);
      const hostname = requestHostname(request, url);
      const rawSlug = url.searchParams.get("slug")?.trim().toLowerCase() ?? "";
      const slug = SLUG_PATTERN.test(rawSlug) && rawSlug.length <= 80 ? rawSlug : null;
      if (!hostname && !slug) {
        return jsonResponse({ error: "slug_or_hostname_required", requestId: id }, 422);
      }

      // 1. O domínio manda: se estiver cadastrado em um tenant, é esse tenant.
      let tenant: TenantRow | null = null;
      if (hostname) {
        const matches = (await dependencies.findActiveTenantsByHostname(hostname)).filter((row) =>
          tenantHasHostname(row.config, hostname),
        );
        if (matches.length === 1) tenant = matches[0];
      }
      // 2. Domínio não cadastrado (testes, localhost, host do Celomar): pelo slug.
      //    A resposta é só pública, então o slug não expõe dado interno.
      if (!tenant && slug) tenant = await dependencies.findActiveTenantBySlug(slug);
      if (!tenant) return jsonResponse({ error: "tenant_not_found", requestId: id }, 404);

      return jsonResponse(
        publicTenantConfig({ ...(tenant.config as Json), slug: tenant.slug }),
        200,
        {
          "cache-control": "public, max-age=60",
          // O tenant depende do Origin: um cache compartilhado não pode
          // entregar a resposta de um domínio a outro.
          vary: "Origin",
        },
      );
    } catch {
      return jsonResponse(
        {
          error: {
            code: "INTERNAL_ERROR",
            message: "Não foi possível processar a solicitação.",
            requestId: id,
          },
        },
        500,
      );
    }
  };
}
