import { useCallback, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { explicarErro } from "@/lib/eva/campaigns/message-library";

export const chaveArvore = (empresaId: string) =>
  ["eva", "message-library", "arvore", empresaId] as const;

/** Classes para dialogs que rolam por dentro no celular (375 px). */
export const CLASSE_DIALOG =
  "max-h-[92dvh] w-[calc(100vw-1rem)] max-w-2xl overflow-y-auto rounded-lg p-4 sm:p-6";

/**
 * Roda uma ação do banco com aviso de sucesso ou de erro em português e atualiza a árvore.
 * Devolve true quando deu certo.
 */
export function useAcao(empresaId: string) {
  const queryClient = useQueryClient();
  const [ocupado, setOcupado] = useState(false);
  const executar = useCallback(
    async (acao: () => Promise<unknown>, sucesso: string): Promise<boolean> => {
      setOcupado(true);
      try {
        await acao();
        toast.success(sucesso);
        await queryClient.invalidateQueries({ queryKey: chaveArvore(empresaId) });
        return true;
      } catch (erro) {
        toast.error(explicarErro(erro));
        return false;
      } finally {
        setOcupado(false);
      }
    },
    [empresaId, queryClient],
  );
  return { ocupado, executar };
}
