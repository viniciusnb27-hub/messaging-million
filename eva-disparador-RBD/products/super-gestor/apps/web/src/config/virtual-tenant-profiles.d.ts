/** Montado por vite.config.ts (tenantProfilesPlugin): só o tenant do perfil do build. */
declare module "virtual:tenant-profiles" {
  /** Mesmos nomes de TENANT_PROFILES (src/config/tenant-bundle.ts). */
  export const tenantProfiles: Partial<Record<"cruzeiro" | "flow" | "celomar", unknown>>;
}
