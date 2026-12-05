import { Navigate } from "react-router-dom";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getEvaV11Module } from "@/lib/eva/v11/modules";
import { isEvaV11ModuleAllowed } from "@/lib/eva/v11/module-access";
import { diretoriaRedirectPessoal } from "@/lib/eva/diretoria-telas-pessoais";

/**
 * Applies the same capability + feature-flag pair to direct V11 deep links as
 * to navigation surfaces. Server-side RLS and RPC checks remain authoritative.
 */
export function V11ModuleRouteGuard({
  moduleKey,
  children,
  fallbackPath = "/dashboard",
}: {
  moduleKey: string;
  children: React.ReactNode;
  /** Use a non-privileged compatibility surface when guarding a dashboard itself. */
  fallbackPath?: string;
}) {
  const runtime = useEvaV11Runtime();
  const module = getEvaV11Module(moduleKey);

  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!isEvaV11ModuleAllowed(module, runtime.data)) {
    // Tela pessoal de vendedor aberta pela Diretoria: vai para a visão gerencial.
    const gerencial = module ? diretoriaRedirectPessoal(module.path, runtime.data) : null;
    return <Navigate to={gerencial ?? fallbackPath} replace />;
  }

  return <>{children}</>;
}
