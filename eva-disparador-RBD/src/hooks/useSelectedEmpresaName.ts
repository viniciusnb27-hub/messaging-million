import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";

/** Human name of the company the runtime context is scoped to, when the session lists it. */
export function useSelectedEmpresaName() {
  const runtime = useEvaV11Runtime();
  const availableEmpresas = useAvailableEmpresas();
  return availableEmpresas.empresas.find((empresa) => empresa.id === runtime.data?.empresaId)?.name;
}
