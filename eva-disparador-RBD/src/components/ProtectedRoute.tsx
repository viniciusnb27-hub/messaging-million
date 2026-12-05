import { Navigate, useLocation } from "react-router-dom";
import { ErrorState, evaBrandAssets } from "@/components/eva";
import { useAuth } from "@/hooks/useAuth";
import { useUserRole } from "@/hooks/useUserRole";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useEmpresaDefaultRanking } from "@/hooks/useEmpresaRuntimeContexts";
import { ensureSelectedEmpresaId } from "@/lib/empresa-selection";
import { getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { isSupervisorAllowedPath, supervisorHomePath } from "@/lib/eva/supervisor-route-access";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";
import { useAuthStore } from "@/stores/authStore";

const CLIENT_ALLOWED = ["/inbox", "/appointments", "/transfers", "/cliente/saude"];
// /settings = Perfil da própria pessoa (nome, e-mail, senha); o conteúdo é decidido pela própria tela.
const SELLER_ALLOWED_PREFIXES = ["/crm", "/inbox", "/financeiro/pessoas", "/settings"];
const SELLER_RESTRICTED_PATHS = [
  "/crm/aquisicao",
  "/crm/lead-vault",
  "/crm/mobimedical-archive",
  "/crm/mobimedical-auth-reconcile",
  "/crm/parceiros",
  "/crm/configuracoes",
  "/campaigns",
] as const;

function isSellerRestrictedPath(pathname: string) {
  return SELLER_RESTRICTED_PATHS.some(
    (restricted) => pathname === restricted || pathname.startsWith(`${restricted}/`),
  );
}

function isSellerAllowedPath(pathname: string) {
  return (
    pathname === "/financeiro" ||
    SELLER_ALLOWED_PREFIXES.some(
      (allowed) => pathname === allowed || pathname.startsWith(`${allowed}/`),
    )
  );
}

function isV11PlannedPath(pathname: string) {
  return EVA_V11_MODULES.some(
    (module) => pathname === module.path || pathname.startsWith(`${module.path}/`),
  );
}

export function ProtectedRoute({ children }: { children: React.ReactNode }) {
  const { user, loading, signOut } = useAuth();
  const { role, roles = [], active, loading: roleLoading } = useUserRole();
  const { empresas = [], loading: availableEmpresasLoading } = useAvailableEmpresas();
  const ranking = useEmpresaDefaultRanking(empresas);
  const empresasLoading = availableEmpresasLoading || ranking.loading;
  const location = useLocation();
  const isCLevel = roles.includes("c_level");
  const selectedEmpresaId =
    user && !empresasLoading
      ? ensureSelectedEmpresaId(
          user.id,
          empresas.map((empresa) => empresa.id),
          ranking.rankedIds,
        )
      : null;
  const hasBootstrapped = useAuthStore((s) => s.hasBootstrapped);

  if (!hasBootstrapped || loading || (user && (roleLoading || empresasLoading))) {
    return (
      <div className="flex min-h-screen items-center justify-center bg-background">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </div>
    );
  }

  if (!user) {
    const next = `${location.pathname}${location.search}${location.hash}`;
    return <Navigate to={`/login?next=${encodeURIComponent(next)}`} replace />;
  }

  // The patient portal is a self-service surface, not an employee operation.
  // Backend RPCs still require verified identity and an exact ACTIVE client link.
  // No other route, role or company capability is granted by this exception.
  if (location.pathname === "/cliente/saude" && active) return <>{children}</>;

  if (location.pathname !== "/selecionar-operacao" && !selectedEmpresaId) {
    return (
      <div className="flex min-h-svh items-center justify-center px-4 py-8">
        <div className="w-full max-w-2xl">
          <ErrorState
            code="403"
            title="Nenhuma unidade autorizada"
            description="Seu acesso está ativo, mas ainda não há uma unidade ou produto EVA liberado para este usuário. Solicite a liberação a um administrador."
            illustration={evaBrandAssets.accessBlocked}
            actions={[
              { label: "Voltar ao login", href: "/login" },
              { label: "Encerrar sessão", onClick: signOut, variant: "outline" },
            ]}
          />
        </div>
      </div>
    );
  }

  if (!active) {
    return (
      <div className="flex min-h-svh items-center justify-center px-4 py-8">
        <div className="w-full max-w-4xl">
          <ErrorState
            code="403"
            title="Acesso desativado"
            description="Procure um Super Admin para reativar sua conta e liberar novamente o acesso ao painel."
            illustration={evaBrandAssets.accessBlocked}
            actions={[
              { label: "Voltar ao login", href: "/login" },
              { label: "Encerrar sessão", onClick: signOut, variant: "outline" },
            ]}
          />
        </div>
      </div>
    );
  }

  if (location.pathname === "/marketplace" && !isCLevel) {
    return <Navigate to={role === "seller" ? "/crm" : "/dashboard"} replace />;
  }

  if (location.pathname.startsWith("/admin") && role !== "admin" && role !== "c_level") {
    return (
      <Navigate
        to={role === "seller" ? "/crm" : role === "client" ? "/inbox" : "/dashboard"}
        replace
      />
    );
  }

  // GES-07: antes do atalho das rotas V11, porque /financeiro/* e /gestao/* também são V11.
  if (role === "supervisor" && !isSupervisorAllowedPath(location.pathname, roles)) {
    return <Navigate to={supervisorHomePath(roles, getStoredEvaWorkContext(user.id))} replace />;
  }

  // V11 routes are authorized by their own module gate (feature flag + capability)
  // and every server-side RPC/command must re-check authorization. This prevents
  // legacy role allowlists from becoming the authority for new modules.
  if (isV11PlannedPath(location.pathname)) {
    return <>{children}</>;
  }

  if (role === "seller") {
    if (isSellerRestrictedPath(location.pathname) || !isSellerAllowedPath(location.pathname)) {
      return <Navigate to="/crm/meu-dia" replace />;
    }
  }

  if (role === "client") {
    const allowed = CLIENT_ALLOWED.some(
      (p) => location.pathname === p || location.pathname.startsWith(`${p}/`),
    );
    if (!allowed) return <Navigate to="/inbox" replace />;
  }

  return <>{children}</>;
}
