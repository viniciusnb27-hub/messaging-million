import { LogOut, ShieldCheck } from "lucide-react";
import { Navigate, useNavigate } from "react-router-dom";
import { BrandMark, GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { useAuth } from "@/hooks/useAuth";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useEmpresaDefaultRanking } from "@/hooks/useEmpresaRuntimeContexts";
import { useUserRole } from "@/hooks/useUserRole";
import { ensureSelectedEmpresaId } from "@/lib/empresa-selection";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { useFranquiaAcessoPorFlag } from "@/hooks/useFranquiaAcessoPorFlag";
import { resolveHomePorPerfil } from "@/lib/eva/menu-por-perfil";

export default function SelectEmpresaPage() {
  const navigate = useNavigate();
  const { user, signOut } = useAuth();
  const { empresas, loading: availableEmpresasLoading } = useAvailableEmpresas();
  const ranking = useEmpresaDefaultRanking(empresas);
  const loading = availableEmpresasLoading || ranking.loading;
  const { role, roles } = useUserRole();
  const runtime = useEvaV11Runtime();
  const selectedEmpresaId = loading
    ? null
    : ensureSelectedEmpresaId(
        user?.id,
        empresas.map((empresa) => empresa.id),
        ranking.rankedIds,
      );
  const franquiaAcesso = useFranquiaAcessoPorFlag(runtime.data);
  const landingPath = resolveHomePorPerfil({
    role,
    isCLevel: roles.includes("c_level"),
    context: runtime.data,
    activeContext: getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(user?.id)),
    acesso: franquiaAcesso.data,
  });

  return (
    <main className="flex min-h-svh items-center justify-center bg-background px-4 py-8 sm:p-8">
      <GlassCard className="w-full max-w-3xl p-5 sm:p-8">
        <div className="flex flex-wrap items-start justify-between gap-4 border-b border-border/70 pb-6">
          <BrandMark compact subtitle="Yatta Tecnologia · EVA ALL IN ONE" />
          <StatusBadge tone="success">
            <ShieldCheck className="size-3.5" />
            Acesso autorizado
          </StatusBadge>
        </div>

        {selectedEmpresaId ? <Navigate to={landingPath} replace /> : null}

        <div className="mt-7 space-y-2">
          <h1 className="text-2xl font-semibold tracking-tight text-foreground sm:text-3xl">
            Contexto EVA
          </h1>
          <p className="max-w-2xl text-sm leading-6 text-muted-foreground sm:text-base">
            A EVA abre direto na empresa em que você tem mais acesso.
          </p>
        </div>

        {loading ? (
          <div
            className="flex min-h-48 items-center justify-center"
            role="status"
            aria-live="polite"
          >
            <span className="size-7 animate-spin rounded-full border-2 border-primary border-t-transparent" />
          </div>
        ) : empresas.length ? (
          <div className="mt-7 rounded-2xl border border-primary/25 bg-primary/10 p-5 text-sm leading-6 text-foreground">
            Contexto autorizado encontrado. Redirecionando para sua área EVA…
          </div>
        ) : (
          <div className="mt-7 rounded-2xl border border-warning/35 bg-warning/10 p-5 text-sm leading-6 text-foreground">
            Nenhuma operação está liberada para este acesso. Solicite a um administrador a liberação
            de uma empresa.
          </div>
        )}

        <div className="mt-8 flex justify-end border-t border-border/70 pt-5">
          <Button variant="ghost" onClick={() => void signOut()}>
            <LogOut className="size-4" />
            Encerrar sessão
          </Button>
        </div>
      </GlassCard>
    </main>
  );
}
