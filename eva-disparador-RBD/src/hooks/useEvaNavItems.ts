import { aplicarVenderNoMenu, getDesktopEvaNavItems } from "@/components/eva/nav";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useFranquiaAcessoPorFlag } from "@/hooks/useFranquiaAcessoPorFlag";
import type { AppRole } from "@/hooks/useUserRole";
import { aplicarMenuPorPerfil } from "@/lib/eva/menu-por-perfil";
import type { EvaWorkContext } from "@/lib/eva/role-surface-registry";

/** Menu da barra lateral e do celular: o menu base mais as regras por perfil (todas em flag). */
export function useEvaNavItems(
  role: AppRole | null,
  roles: readonly string[] | undefined,
  ownerCLevel: boolean,
  activeContext?: EvaWorkContext | null,
) {
  const runtime = useEvaV11Runtime();
  const acesso = useFranquiaAcessoPorFlag(runtime.data);
  const base = getDesktopEvaNavItems(role, ownerCLevel, activeContext);
  const menu = aplicarMenuPorPerfil([...base], {
    context: runtime.data,
    roles: roles?.length ? roles : role ? [role] : [],
    acesso: acesso.data,
    ownerCLevel,
    activeContext,
  });
  return aplicarVenderNoMenu(menu, runtime.data, activeContext);
}
