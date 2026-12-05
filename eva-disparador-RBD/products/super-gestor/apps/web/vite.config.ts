import { readFileSync } from "node:fs";
import { fileURLToPath, URL } from "node:url";
import tailwindcss from "@tailwindcss/vite";
import react from "@vitejs/plugin-react";
import { loadEnv, type Plugin } from "vite";
import { configDefaults, defineConfig } from "vitest/config";
import { tenantDescription } from "./src/config/branding";
import { withProfileChargeTerms } from "./src/config/profile-charge-terms";
import {
  TENANT_PROFILES,
  bundledTenantProfiles,
  parseTenantProfile,
  sanitizeTenantForBundle,
  type TenantProfile,
} from "./src/config/tenant-bundle";

const TENANT_PROFILES_MODULE = "virtual:tenant-profiles";
const RESOLVED_TENANT_PROFILES_MODULE = `\0${TENANT_PROFILES_MODULE}`;

function localPath(relative: string): string {
  return fileURLToPath(new URL(relative, import.meta.url));
}

interface ProfileFiles {
  tenant: string;
  rules?: { path: string; source: string };
}

/** Arquivos de cada perfil (o cruzeiro usa o tenant gerado pelo provision). */
const profileFiles: Record<TenantProfile, ProfileFiles> = {
  cruzeiro: { tenant: localPath("./src/config/tenant.generated.json") },
  flow: { tenant: localPath("../../tenants/eva-flow.json") },
  celomar: {
    tenant: localPath("../../tenants/celomar-patrimonio.json"),
    // Juros, multa e mora sugeridos (business-rules), como o provision faz no generated.
    rules: {
      path: localPath("../../config/tenants/celomar-patrimonio/business-rules.json"),
      source: "config/tenants/celomar-patrimonio/business-rules.json",
    },
  },
};

function readJson(path: string): unknown {
  return JSON.parse(readFileSync(path, "utf8")) as unknown;
}

function loadProfileTenant(profile: TenantProfile): unknown {
  const files = profileFiles[profile];
  const tenant = readJson(files.tenant);
  const withRules = files.rules
    ? withProfileChargeTerms(tenant, readJson(files.rules.path), files.rules.source)
    : tenant;
  return sanitizeTenantForBundle(withRules);
}

function escapeHtml(value: string): string {
  return value
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

interface PublicTenantShape {
  branding?: { productName?: unknown };
  modules?: unknown;
}

/**
 * Módulo virtual com o tenant do perfil do build, já sem dados sensíveis
 * (ver src/config/tenant-bundle.ts). Nos testes (Vitest) leva os três perfis,
 * porque os testes trocam VITE_TENANT_PROFILE em tempo de execução.
 */
function tenantProfilesPlugin(buildProfile: string | undefined): Plugin {
  const isVitest = Boolean(process.env.VITEST);
  const profiles: readonly TenantProfile[] = isVitest
    ? TENANT_PROFILES
    : bundledTenantProfiles(buildProfile);
  const singleProfile = isVitest ? undefined : parseTenantProfile(buildProfile);

  return {
    name: "yatta-tenant-profiles",
    resolveId(id) {
      return id === TENANT_PROFILES_MODULE ? RESOLVED_TENANT_PROFILES_MODULE : undefined;
    },
    load(id) {
      if (id !== RESOLVED_TENANT_PROFILES_MODULE) return undefined;
      const entries = profiles.map((profile) => {
        const files = profileFiles[profile];
        this.addWatchFile(files.tenant);
        if (files.rules) this.addWatchFile(files.rules.path);
        return [profile, loadProfileTenant(profile)] as const;
      });
      return `export const tenantProfiles = ${JSON.stringify(Object.fromEntries(entries))};\n`;
    },
    transformIndexHtml(html) {
      // Com um perfil definido, a página já sai com o nome e a descrição do tenant.
      if (!singleProfile) return html;
      const tenant = loadProfileTenant(singleProfile) as PublicTenantShape;
      const productName = tenant.branding?.productName;
      if (typeof productName !== "string") return html;
      const modules = Array.isArray(tenant.modules) ? tenant.modules.map(String) : [];
      const description = tenantDescription(productName, (module) => modules.includes(module));
      return html
        .replace(/<title>[^<]*<\/title>/, `<title>${escapeHtml(productName)}</title>`)
        .replace(
          /(<meta\s+name="description"\s+content=")[^"]*(")/,
          `$1${escapeHtml(description)}$2`,
        );
    },
  };
}

export default defineConfig(({ mode }) => {
  const env = loadEnv(mode, process.cwd(), "VITE_");
  const buildProfile = process.env.VITE_TENANT_PROFILE ?? env.VITE_TENANT_PROFILE;

  return {
    plugins: [react(), tailwindcss(), tenantProfilesPlugin(buildProfile)],
    resolve: {
      alias: {
        "@": localPath("./src"),
        "@yatta/domain": localPath("../../packages/domain/src/index.ts"),
        "@yatta/integrations": localPath("../../packages/integrations/src/index.ts"),
      },
    },
    server: {
      host: "127.0.0.1",
      port: 5173,
    },
    build: {
      // Mapas de código (.map) expõem o fonte do app: ficam desligados no build
      // e só voltam com VITE_SOURCEMAP=true (depuração local, nunca em publicação).
      sourcemap: (process.env.VITE_SOURCEMAP ?? env.VITE_SOURCEMAP) === "true",
    },
    test: {
      exclude: [...configDefaults.exclude, "tests/e2e/**"],
    },
  };
});
