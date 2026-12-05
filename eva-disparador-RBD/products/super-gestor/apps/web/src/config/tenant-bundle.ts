/**
 * Tenant embarcado no bundle do front (módulo virtual `virtual:tenant-profiles`,
 * montado pelo plugin em vite.config.ts).
 *
 * - O build de um perfil (`VITE_TENANT_PROFILE=cruzeiro|flow|celomar`) leva só o
 *   tenant desse perfil. Sem perfil definido, o build leva cruzeiro e flow, para
 *   a escolha pelo hostname (evaflow.yattatecnologia.com) continuar funcionando.
 * - Antes de entrar no bundle, o tenant perde os dados que a tela não usa e que
 *   não devem ficar públicos: CNPJ, razão social, administrador inicial e notas
 *   internas de metadata. A razão social vira o nome fantasia (o schema exige o
 *   campo).
 *
 * Arquivo sem imports para rodar também no Node (vite.config.ts).
 */

export const TENANT_PROFILES = ["cruzeiro", "flow", "celomar"] as const;
export type TenantProfile = (typeof TENANT_PROFILES)[number];

export const FLOW_HOSTNAME = "evaflow.yattatecnologia.com";

/** Chaves de metadata lidas pela tela; o resto fica fora do bundle. */
const PUBLIC_METADATA_KEYS = ["chargeTermsDefaults", "moduleSelection", "profileType", "focus"];

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function parseTenantProfile(value: string | undefined): TenantProfile | undefined {
  const normalized = value?.trim().toLowerCase();
  return (TENANT_PROFILES as readonly string[]).includes(normalized ?? "")
    ? (normalized as TenantProfile)
    : undefined;
}

/** Perfil pedido no build; sem ele, o hostname decide entre flow e cruzeiro. */
export function selectTenantProfile(
  buildProfile: string | undefined,
  hostname: string,
): TenantProfile {
  const requested = parseTenantProfile(buildProfile);
  if (requested) return requested;
  if (hostname.trim().toLowerCase() === FLOW_HOSTNAME) return "flow";
  return "cruzeiro";
}

/** Perfis que o build embarca (ver comentário do arquivo). */
export function bundledTenantProfiles(buildProfile: string | undefined): TenantProfile[] {
  const requested = parseTenantProfile(buildProfile);
  return requested ? [requested] : ["cruzeiro", "flow"];
}

/** Remove do tenant o que não pode ir para o JavaScript público. */
export function sanitizeTenantForBundle(tenant: unknown): unknown {
  if (!isRecord(tenant)) return tenant;
  const { initialAdmin: _initialAdmin, ...rest } = tenant;
  const organization = isRecord(tenant.organization) ? tenant.organization : {};
  const tradeName =
    typeof organization.tradeName === "string" ? organization.tradeName : "Organização";
  const { taxId: _taxId, legalName: _legalName, ...publicOrganization } = organization;
  const metadata = isRecord(tenant.metadata) ? tenant.metadata : {};
  return {
    ...rest,
    organization: {
      ...publicOrganization,
      tradeName,
      legalName: tradeName.length >= 3 ? tradeName : `${tradeName} —`,
    },
    metadata: Object.fromEntries(
      Object.entries(metadata).filter(([key]) => PUBLIC_METADATA_KEYS.includes(key)),
    ),
  };
}
