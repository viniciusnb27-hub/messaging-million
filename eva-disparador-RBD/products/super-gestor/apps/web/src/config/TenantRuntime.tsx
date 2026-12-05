import {
  createContext,
  useContext,
  useEffect,
  useLayoutEffect,
  useMemo,
  useState,
  type ReactNode,
} from "react";
import { tenantProfiles } from "virtual:tenant-profiles";
import type { PlatformModule, TenantConfig } from "@yatta/tenant-config";
import { parseTenantConfig, resolveModules } from "@yatta/tenant-config";
import { resolveRuntimeModules } from "./runtime-modules";
import { applyTenantBranding, tenantDescription } from "./branding";
import { TENANT_PROFILES, selectTenantProfile } from "./tenant-bundle";
import { resolveTenantByHost, type TenantRuntimeRow } from "./tenant-host-runtime";
import { TenantNotFound } from "./TenantNotFound";
import { supabase } from "../lib/supabase";

/** Imagem única: o cliente vem da RPC `gestor.get_tenant_runtime` pelo host. Nasce desligado. */
const HOST_RUNTIME = import.meta.env.VITE_TENANT_HOST_RUNTIME === "true";
/** Perfis estáticos do bundle como rede de segurança (Celomar/Luto) até o trem entrar. */
const STATIC_FALLBACK = import.meta.env.VITE_TENANT_STATIC_FALLBACK === "true";

async function fetchTenantRuntime(host: string): Promise<TenantRuntimeRow | null> {
  const result = (await supabase.rpc("get_tenant_runtime", { p_host: host })) as {
    data: TenantRuntimeRow | null;
    error: { message: string } | null;
  };
  const { data, error } = result;
  if (error) throw new Error(error.message);
  return data ?? null;
}

interface TenantRuntimeContextValue {
  tenant: TenantConfig;
  modules: PlatformModule[];
  loading: boolean;
  error?: string;
  hasModule: (module: PlatformModule) => boolean;
}

const TenantRuntimeContext = createContext<TenantRuntimeContextValue | null>(null);

/**
 * Tenant inicial: o do perfil do build (VITE_TENANT_PROFILE), que é o único
 * embarcado no bundle (ver vite.config.ts e tenant-bundle.ts). Sem perfil no
 * build, o hostname decide entre flow e cruzeiro.
 */
function getInitialTenantConfig(): TenantConfig {
  const buildProfile = import.meta.env.VITE_TENANT_PROFILE as string | undefined;
  const hostname = typeof window === "undefined" ? "" : window.location.hostname;
  const profile = selectTenantProfile(buildProfile, hostname);
  const bundled =
    tenantProfiles[profile] ??
    TENANT_PROFILES.map((name) => tenantProfiles[name]).find((value) => value !== undefined);
  return parseTenantConfig(bundled);
}

export function TenantRuntimeProvider({ children }: { children: ReactNode }) {
  const fallback = useMemo(getInitialTenantConfig, []);
  const [tenant, setTenant] = useState<TenantConfig>(fallback);
  const [loading, setLoading] = useState(
    HOST_RUNTIME || Boolean(import.meta.env.VITE_TENANT_RUNTIME_URL),
  );
  const [error, setError] = useState<string>();
  const [notFound, setNotFound] = useState(false);

  // Layout effect: roda antes dos efeitos das páginas, que refinam o título da aba.
  useLayoutEffect(() => {
    if (HOST_RUNTIME && (loading || notFound)) return;
    const enabled = new Set<PlatformModule>(resolveModules(tenant.modules));
    applyTenantBranding(
      tenant.branding,
      tenantDescription(tenant.branding.productName, (module) => enabled.has(module)),
    );
  }, [tenant, loading, notFound]);

  useEffect(() => {
    if (!HOST_RUNTIME) return;
    let cancelled = false;
    void resolveTenantByHost(window.location.host, {
      rpc: fetchTenantRuntime,
      ...(STATIC_FALLBACK ? { staticFallback: () => fallback } : {}),
    }).then((result) => {
      if (cancelled) return;
      if (result.status === "ok") {
        setTenant(result.tenant);
        setError(undefined);
        setNotFound(false);
      } else {
        setNotFound(true);
        if (result.status === "error") setError(result.message);
      }
      setLoading(false);
    });
    return () => {
      cancelled = true;
    };
  }, [fallback]);

  useEffect(() => {
    if (HOST_RUNTIME) return;
    const runtimeUrl = import.meta.env.VITE_TENANT_RUNTIME_URL as string | undefined;
    if (!runtimeUrl) return;

    const controller = new AbortController();
    const slug = (import.meta.env.VITE_TENANT_SLUG as string | undefined) ?? fallback.slug;
    const url = new URL(runtimeUrl);
    url.searchParams.set("slug", slug);
    url.searchParams.set("hostname", window.location.hostname);

    void fetch(url, { signal: controller.signal })
      .then(async (response) => {
        if (!response.ok) throw new Error(`Tenant runtime HTTP ${response.status}`);
        return response.json() as Promise<unknown>;
      })
      .then((body) => {
        setTenant(parseTenantConfig(body));
        setError(undefined);
      })
      .catch((runtimeError: unknown) => {
        if (runtimeError instanceof DOMException && runtimeError.name === "AbortError") return;
        setError(runtimeError instanceof Error ? runtimeError.message : "Falha no tenant runtime");
      })
      .finally(() => setLoading(false));

    return () => controller.abort();
  }, [fallback.slug]);

  const modules = useMemo(
    () => resolveRuntimeModules(tenant.modules, { loading, error }),
    [tenant.modules, loading, error],
  );
  const moduleSet = useMemo(() => new Set(modules), [modules]);

  const value = useMemo<TenantRuntimeContextValue>(
    () => ({
      tenant,
      modules,
      loading,
      ...(error ? { error } : {}),
      hasModule: (module) => moduleSet.has(module),
    }),
    [tenant, modules, loading, error, moduleSet],
  );

  if (HOST_RUNTIME && notFound) return <TenantNotFound {...(error ? { message: error } : {})} />;
  // Sem isso o perfil estático do bundle (outro cliente) aparece até a RPC responder.
  if (HOST_RUNTIME && loading) return <div aria-busy="true" role="status" />;

  return <TenantRuntimeContext.Provider value={value}>{children}</TenantRuntimeContext.Provider>;
}

export function useTenantRuntime(): TenantRuntimeContextValue {
  const context = useContext(TenantRuntimeContext);
  if (!context) throw new Error("useTenantRuntime must be used within TenantRuntimeProvider.");
  return context;
}
