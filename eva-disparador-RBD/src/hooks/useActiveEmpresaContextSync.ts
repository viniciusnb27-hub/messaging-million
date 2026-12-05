import { useEffect } from "react";
import { rawRpc } from "@/integrations/supabase/rpc";

/** Flag da EVA (nasce desligada): só com ela a troca de empresa vai para o servidor. */
export const ACTIVE_CONTEXT_SYNC_FLAG = "eva.login_unico_contexto";

const syncedKey = (userId: string) => `eva:active-context-synced:${userId}`;

function readSynced(userId: string) {
  try {
    return window.sessionStorage.getItem(syncedKey(userId));
  } catch {
    return null;
  }
}

function writeSynced(userId: string, value: string) {
  try {
    window.sessionStorage.setItem(syncedKey(userId), value);
  } catch {
    // Blocked storage: the sync just runs again on the next page load.
  }
}

/**
 * Login único: the company picked in the EVA switcher is also kept on the server
 * (eva_set_active_context), so GestorFlow, MobiPedidos and Cruzeiro Life open in the
 * same company. Best effort: once per company per tab, and a missing RPC or a denied
 * call never blocks the EVA.
 */
export async function syncActiveEmpresaContext(userId: string, empresaId: string) {
  if (typeof window === "undefined" || readSynced(userId) === empresaId) return false;
  try {
    const { error } = await rawRpc("eva_set_active_context", {
      p_empresa_id: empresaId,
      p_product_tenant_id: null,
      p_source: "eva",
    });
    // Só marca como sincronizada quando o servidor aceitou: falha tenta de novo na próxima página.
    if (error) return false;
    writeSynced(userId, empresaId);
    return true;
  } catch {
    return false;
  }
}

export function useActiveEmpresaContextSync(
  userId: string | undefined,
  empresaId: string | undefined,
) {
  useEffect(() => {
    if (!userId || !empresaId) return;
    void syncActiveEmpresaContext(userId, empresaId);
  }, [userId, empresaId]);
}
