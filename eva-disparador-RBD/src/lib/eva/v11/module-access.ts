import type { EvaV11ModuleDefinition } from "@/lib/eva/v11/modules";
import {
  hasEvaV11Capability,
  hasEvaV11Flag,
  type EvaV11RuntimeContext,
} from "@/lib/eva/v11/runtime";
import { hasFinanceWorkspaceReadAccess } from "@/lib/eva/v11/finance-workspace";
import { isDiretoria, isTelaPessoalDeVendedor } from "@/lib/eva/diretoria-telas-pessoais";
import { FLAG_VENDER_V1 } from "@/lib/eva/vender/contract";
import type { EvaWorkContext } from "@/lib/eva/role-surface-registry";

/** The capability + feature-flag pair of a V11 module, for one company's context. */
export function isEvaV11ModuleAllowed(
  module: EvaV11ModuleDefinition | null | undefined,
  context: EvaV11RuntimeContext | null | undefined,
) {
  if (!module || !context) return false;
  // A Diretoria administra e não vende: telas da carteira pessoal ficam fora (26/10).
  if (isDiretoria(context) && isTelaPessoalDeVendedor(module.path)) return false;
  const hasAllowedRole = module.roles.some((role) => context.roles?.includes(role) ?? false);
  return (
    hasAllowedRole &&
    (module.flag ? hasEvaV11Flag(context, module.flag) : true) &&
    (module.key.startsWith("finance.")
      ? hasFinanceWorkspaceReadAccess(context, module.capability)
      : hasEvaV11Capability(context, module.capability))
  );
}

/**
 * Modo vendedor ativo: só quando o runtime diz explicitamente que eva.vender_v1 está ligada, a
 * pessoa é vendedor (papel seller) e o contexto "Atuar como" é o de vendedor. Sem contexto
 * informado, vale só para quem não tem também o papel de supervisor. Diretoria (c_level, admin)
 * e demais papéis ficam na tela de sempre. Sem runtime ou com flag desligada: false.
 */
export function isVenderModeActive(
  context: EvaV11RuntimeContext | null | undefined,
  activeContext?: EvaWorkContext | null,
) {
  if (!context || !hasEvaV11Flag(context, FLAG_VENDER_V1)) return false;
  if (isDiretoria(context)) return false;
  const roles = context.roles ?? [];
  if (roles.includes("admin")) return false;
  if (!roles.includes("seller")) return false;
  if (activeContext) return activeContext === "seller";
  return !roles.includes("supervisor");
}
