import { BriefcaseBusiness, type LucideIcon } from "lucide-react";
import type { AppRole } from "@/hooks/useUserRole";
import {
  ehSomenteFranquia,
  filtrarNavParaFranquia,
  type FranquiaAcesso,
} from "@/lib/eva/franquia-acesso";
import type { EvaWorkContext } from "@/lib/eva/role-surface-registry";
import { FLAG_FRANQUIA_TELAS, aplicarTelasUnificadasNoMenu } from "@/lib/eva/franquia-telas";
import { isLegacyMenuHiddenHref } from "@/lib/eva/v11/hidden-workspaces";
import { hasEvaV11Flag, type EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";
import { resolveEvaPostLoginPath } from "@/lib/eva/v11/workspace-routing";
import { isVenderModeActive } from "@/lib/eva/v11/module-access";
import { VENDER_ROUTES } from "@/lib/eva/vender/contract";

/**
 * Menu e tela inicial por perfil (Trem 47 / F5a-2). Tudo atrás de flags da empresa, todas
 * desligadas: com a flag desligada cada função devolve exatamente o que já existia.
 * Isto só espelha a tela; RLS e RPC continuam sendo a autoridade.
 */
export const FLAG_HOME_POR_PERFIL = "eva.home_por_perfil";
export const FLAG_MENU_FRANQUIA = "eva.franquia_menu_acesso";
export const FLAG_MENU_SEM_LEGADO = "eva.menu_sem_legado";

type ItemDeMenu = { title: string; href: string; icon: LucideIcon; priority?: number };
const ITEM_MINHA_UNIDADE: ItemDeMenu = {
  title: "Minha Unidade",
  href: "/franquia",
  icon: BriefcaseBusiness,
  priority: 1,
};
/** Quem não tem o papel global franchise_manager usa o painel da unidade (RPC da F8). */
const ITEM_PAINEL_UNIDADE: ItemDeMenu = { ...ITEM_MINHA_UNIDADE, href: "/franquia/unidade" };

/** As telas /franquia exigem o papel global franchise_manager; a RPC informa em telasFranquia. */
export function temTelasFranquia(
  roles: readonly string[],
  acesso: FranquiaAcesso | null | undefined,
) {
  return acesso?.telasFranquia ?? roles.includes("franchise_manager");
}

/** Prefixo das flags de módulo por empresa: `eva.modulo_empresa.<primeiro-trecho-da-rota>`. */
export const PREFIXO_MODULO_EMPRESA = "eva.modulo_empresa.";
const SEMPRE_NO_MENU = ["dashboard", "empresa", "selecionar-operacao"];

/**
 * Módulos por empresa (empresa cliente, ex.: Cruzeiro, Celomar). Com `eva.home_por_perfil` ligada e
 * ao menos uma flag `eva.modulo_empresa.*` ligada, o menu só mostra os módulos listados (mais a
 * Visão geral e a empresa). Sem nenhuma flag desse tipo a empresa vê tudo, como hoje.
 */
export function filtrarModulosDaEmpresa<T extends { href: string }>(
  items: T[],
  context: EvaV11RuntimeContext | null | undefined,
): T[] {
  if (!hasEvaV11Flag(context, FLAG_HOME_POR_PERFIL)) return items;
  const liberados = Object.entries(context?.featureFlags ?? {})
    .filter(([flag, ligada]) => ligada === true && flag.startsWith(PREFIXO_MODULO_EMPRESA))
    .map(([flag]) => flag.slice(PREFIXO_MODULO_EMPRESA.length));
  if (!liberados.length) return items;
  return items.filter((item) => {
    const trecho = item.href.split(/[?#]/, 1)[0]!.split("/")[1] ?? "";
    return SEMPRE_NO_MENU.includes(trecho) || liberados.includes(trecho);
  });
}

type MenuInput = {
  context: EvaV11RuntimeContext | null | undefined;
  roles: readonly string[];
  acesso: FranquiaAcesso | null | undefined;
  ownerCLevel: boolean;
  activeContext?: EvaWorkContext | null;
};

function ordenar<T extends { priority?: number }>(items: T[]) {
  return items
    .map((item, index) => ({ item, index }))
    .sort((a, b) => (a.item.priority ?? 99) - (b.item.priority ?? 99) || a.index - b.index)
    .map(({ item }) => item);
}

/**
 * Aplica ao menu base: legados fora (flag menu_sem_legado), menu da franquia (Financeiro da
 * Yatta sai; "Minha Unidade" fica em qualquer contexto). Agenda e ranking da F12 já moram em
 * Meu Dia e Minhas vendas, sem item de menu próprio.
 */
export function aplicarMenuPorPerfil<T extends ItemDeMenu>(items: T[], input: MenuInput): T[] {
  const { context, roles, acesso, ownerCLevel } = input;
  let out = items;

  if (hasEvaV11Flag(context, FLAG_MENU_SEM_LEGADO)) {
    out = out.filter((item) => !isLegacyMenuHiddenHref(item.href, context));
  }

  out = filtrarModulosDaEmpresa(out, context);

  // A Diretoria navega pelos espaços executivos: não recebe itens de vendedor nem de franquia.
  if (ownerCLevel) return out;

  if (hasEvaV11Flag(context, FLAG_MENU_FRANQUIA)) {
    out = filtrarNavParaFranquia(out, roles, acesso, ownerCLevel);
    const somenteFranquia = ehSomenteFranquia(roles, acesso, ownerCLevel);
    const supervisorDaUnidade =
      acesso?.papel === "supervisor" || (!acesso?.papel && roles.includes("franchise_manager"));
    const telas = temTelasFranquia(roles, acesso);
    const jaTem = out.some((i) => i.href === "/franquia" || i.href === "/franquia/unidade");
    if (somenteFranquia && !jaTem) {
      if (telas && supervisorDaUnidade) out = ordenar([...out, ITEM_MINHA_UNIDADE as T]);
      else if (!telas && acesso?.vinculado) out = ordenar([...out, ITEM_PAINEL_UNIDADE as T]);
    }
  }

  // Telas unificadas da franquia (flag eva.franquia_telas_unificadas): sem BI nem Aquisição, Clientes
  // e Comissão numa tela só.
  if (
    hasEvaV11Flag(context, FLAG_FRANQUIA_TELAS) &&
    ehSomenteFranquia(roles, acesso, ownerCLevel)
  ) {
    out = aplicarTelasUnificadasNoMenu(out);
  }
  return out;
}

type HomeInput = {
  role: AppRole | null;
  isCLevel: boolean;
  context: EvaV11RuntimeContext | null | undefined;
  /** Contexto escolhido de propósito pela pessoa (seletor "Atuar como"). */
  activeContext?: EvaWorkContext | null;
  acesso?: FranquiaAcesso | null;
  /** true só quando a pessoa acabou de escolher o contexto; na entrada fica false. */
  escolhaExplicita?: boolean;
};

/**
 * Tela inicial por perfil. Diretoria e empresa cliente (C-level) caem na Visão geral; gestor e
 * supervisor de franquia na unidade; vendedor da franquia no Meu Dia. Quem tem papel triplo
 * (Juliana) entra na unidade e só vai para Meu Dia ou Supervisão quando escolhe o contexto.
 * Os demais perfis seguem `resolveEvaPostLoginPath`.
 *
 * Modo vendedor (eva.vender_v1): onde o contexto vendedor abriria o Meu Dia, abre `/vender`.
 * O Campo (`/vender/campo`) depende de `work_mode = field`, que o runtime ainda não expõe;
 * até lá o vendedor de campo também entra em `/vender`.
 */
export function resolveHomePorPerfil(input: HomeInput) {
  const destino = resolverHomeBase(input);
  if (destino !== "/crm/meu-dia") return destino;
  return isVenderModeActive(input.context, "seller") ? VENDER_ROUTES.home : destino;
}

function resolverHomeBase(input: HomeInput) {
  const { role, isCLevel, context, activeContext, acesso, escolhaExplicita } = input;
  const base = () =>
    resolveEvaPostLoginPath({
      role,
      isCLevel,
      context,
      activeContext: escolhaExplicita ? activeContext : undefined,
    });
  if (!hasEvaV11Flag(context, FLAG_HOME_POR_PERFIL)) {
    return resolveEvaPostLoginPath({ role, isCLevel, context, activeContext });
  }
  if (role === "client") return "/cliente/saude";
  const roles = context?.roles ?? (role ? [role] : []);
  if (isCLevel || context?.ownerCLevel === true) return base();
  if (!ehSomenteFranquia(roles, acesso, false)) return base();

  if (escolhaExplicita && activeContext === "seller") return "/crm/meu-dia";
  if (escolhaExplicita && activeContext === "supervisor") return "/supervisao";
  if (acesso?.papel === "vendedor") return "/crm/meu-dia";
  return temTelasFranquia(roles, acesso) ? "/franquia" : "/franquia/unidade";
}

/** O seletor/etiqueta de empresa só aparece para quem tem mais de uma. */
export function mostrarSeletorEmpresa(
  context: EvaV11RuntimeContext | null | undefined,
  totalEmpresas: number,
) {
  return !hasEvaV11Flag(context, FLAG_HOME_POR_PERFIL) || totalEmpresas > 1;
}

/** Rótulo do contexto: com a flag, o neutro "Vendedor"/"Supervisor" (a unidade tem os dois). */
export function rotuloContextoDeTrabalho(
  context: EvaWorkContext,
  runtime: EvaV11RuntimeContext | null | undefined,
) {
  if (!hasEvaV11Flag(runtime, FLAG_MENU_FRANQUIA)) return null;
  return context === "seller" ? "Vendedor" : "Supervisor";
}
