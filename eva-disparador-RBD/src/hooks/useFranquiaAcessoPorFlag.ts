import { useQuery } from "@tanstack/react-query";
import { evaRpc } from "@/integrations/supabase/rpc";
import { useAuthStore } from "@/stores/authStore";
import type { FranquiaAcesso, FranquiaPapel } from "@/lib/eva/franquia-acesso";
import { FLAG_FRANQUIA_TELAS } from "@/lib/eva/franquia-telas";
import { FLAG_HOME_POR_PERFIL, FLAG_MENU_FRANQUIA } from "@/lib/eva/menu-por-perfil";
import { hasEvaV11Flag, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

const lista = (valor: unknown) =>
  Array.isArray(valor) ? valor.filter((x): x is string => typeof x === "string") : [];
const papel = (valor: unknown): FranquiaPapel | null =>
  valor === "supervisor" || valor === "vendedor" ? valor : null;

/** Resposta de `eva_franquia_meu_acesso` em formato seguro; qualquer coisa estranha vira vazio. */
export function parseFranquiaAcesso(raw: unknown): FranquiaAcesso | null {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;
  const unidades = Array.isArray(r.unidades)
    ? r.unidades.flatMap((u) => {
        const x = u as Record<string, unknown> | null;
        const p = papel(x?.papel);
        return x && typeof x.businessUnitId === "string" && p
          ? [{ businessUnitId: x.businessUnitId, nome: String(x.nome ?? ""), papel: p }]
          : [];
      })
    : [];
  return {
    vinculado: r.vinculado === true,
    unidades,
    businessUnitId: typeof r.businessUnitId === "string" ? r.businessUnitId : null,
    papel: papel(r.papel),
    clevel: r.clevel === true,
    somenteFranquia: r.somenteFranquia === true,
    ocultarRotas: lista(r.ocultarRotas),
    menuFranquia: lista(r.menuFranquia),
    telasFranquia: typeof r.telasFranquia === "boolean" ? r.telasFranquia : undefined,
  };
}

/**
 * Vínculo da pessoa com a franquia (RPC `eva_franquia_meu_acesso`). Só consulta com a flag de
 * menu ou de tela inicial ligada; se a RPC falhar, devolve nada e o helper cai no papel global.
 */
export function useFranquiaAcessoPorFlag(context: EvaV11RuntimeContext | null | undefined) {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = context?.empresaId ?? null;
  const ativo =
    hasEvaV11Flag(context, FLAG_MENU_FRANQUIA) ||
    hasEvaV11Flag(context, FLAG_HOME_POR_PERFIL) ||
    hasEvaV11Flag(context, FLAG_FRANQUIA_TELAS);
  return useQuery({
    queryKey: ["franquia-meu-acesso", userId, empresaId],
    enabled: Boolean(ativo && userId && empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await evaRpc("eva_franquia_meu_acesso", { p_empresa_id: empresaId });
      if (error) return null;
      return parseFranquiaAcesso(data);
    },
  });
}
