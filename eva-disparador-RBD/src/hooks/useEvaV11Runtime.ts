import { useQuery } from "@tanstack/react-query";
import { evaRpc } from "@/integrations/supabase/rpc";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

export function useEvaV11Runtime() {
  const user = useAuthStore((state) => state.user);
  const empresaId = getSelectedEmpresaId(user?.id);

  return useQuery({
    queryKey: ["eva-v11-runtime", user?.id, empresaId],
    enabled: Boolean(user?.id && empresaId),
    staleTime: 30_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_my_runtime_context", {
        p_empresa_id: empresaId,
      });
      if (error) throw new Error(error.message || "eva_runtime_context_failed");
      return data as EvaV11RuntimeContext;
    },
  });
}
