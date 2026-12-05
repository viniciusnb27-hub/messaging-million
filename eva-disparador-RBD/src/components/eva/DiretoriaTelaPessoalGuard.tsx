import { Navigate } from "react-router-dom";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { diretoriaRedirectPessoal } from "@/lib/eva/diretoria-telas-pessoais";

/** Tela pessoal de vendedor fora do módulo V11: a Diretoria vai para a visão gerencial. */
export function DiretoriaTelaPessoalGuard({
  path,
  children,
}: {
  path: string;
  children: React.ReactNode;
}) {
  const runtime = useEvaV11Runtime();
  if (runtime.isLoading) return <V11ReadModelLoading />;
  const gerencial = diretoriaRedirectPessoal(path, runtime.data);
  if (gerencial) return <Navigate to={gerencial} replace />;
  return <>{children}</>;
}
