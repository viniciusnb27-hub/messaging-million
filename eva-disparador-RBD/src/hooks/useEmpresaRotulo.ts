import { useSelectedEmpresaName } from "@/hooks/useSelectedEmpresaName";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { rotuloEmpresa } from "@/lib/eva/empresa-rotulo";

/** Nome da empresa para o cabeçalho e os títulos. Dados cadastrais usam o nome real. */
export function useEmpresaRotulo() {
  const runtime = useEvaV11Runtime();
  const empresaName = useSelectedEmpresaName();
  return rotuloEmpresa(runtime.data?.empresaId, empresaName);
}
