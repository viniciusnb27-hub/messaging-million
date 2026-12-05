import { useEffect, useState } from "react";
import { evaRpc } from "@/integrations/supabase/rpc";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import type { FranquiaAcesso } from "@/lib/eva/franquia-acesso";
import { useAuthStore } from "@/stores/authStore";

/**
 * Vínculo de quem está logado com a franquia (RPC eva_franquia_meu_acesso).
 * Sem sessão ou sem empresa: null. Erro (ex.: migration ainda não aplicada): null,
 * e a tela cai na regra só por papel (franchise_manager).
 */
export function useFranquiaAcesso() {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = getSelectedEmpresaId(userId);
  const [acesso, setAcesso] = useState<FranquiaAcesso | null>(null);
  const [loading, setLoading] = useState(Boolean(userId && empresaId));

  useEffect(() => {
    if (!userId || !empresaId) {
      setAcesso(null);
      setLoading(false);
      return;
    }
    let cancelled = false;
    setLoading(true);
    evaRpc("eva_franquia_meu_acesso", { p_empresa_id: empresaId }).then(
      ({ data, error }) => {
        if (cancelled) return;
        setAcesso(error ? null : ((data as FranquiaAcesso | null) ?? null));
        setLoading(false);
      },
      () => {
        if (cancelled) return;
        setAcesso(null);
        setLoading(false);
      },
    );
    return () => {
      cancelled = true;
    };
  }, [userId, empresaId]);

  return { acesso, loading };
}
