/**
 * Acesso de quem é da franquia (Trem 47 / F8).
 *
 * Dentro da franquia só existem dois papéis: supervisor (também vende) e vendedor.
 * Quem é só de franquia não vê as áreas internas da Yatta (Financeiro, Operação,
 * Pessoas, Produtos, Trabalho, Agentes). A fonte é a RPC `eva_franquia_meu_acesso`;
 * o papel global `franchise_manager` sem papel da Yatta já basta para bloquear
 * (vale mesmo antes da RPC responder ou se ela falhar).
 * Isto é espelho de tela: RLS/RPC continuam sendo a autoridade.
 */

export type FranquiaPapel = "supervisor" | "vendedor";

export type FranquiaAcesso = {
  vinculado: boolean;
  unidades: Array<{ businessUnitId: string; nome: string; papel: FranquiaPapel }>;
  businessUnitId: string | null;
  papel: FranquiaPapel | null;
  clevel: boolean;
  somenteFranquia: boolean;
  ocultarRotas: string[];
  menuFranquia: string[];
  /** As telas /franquia (exigem o papel global franchise_manager). */
  telasFranquia?: boolean;
};

const YATTA_ROLES = ["admin", "c_level", "sales_manager"];

export const ROTAS_YATTA_OCULTAS_PARA_FRANQUIA = [
  "/financeiro",
  "/operacao",
  "/pessoas",
  "/produtos",
  "/trabalho",
  "/agents",
] as const;

function casaRota(pathname: string, rota: string) {
  return pathname === rota || pathname.startsWith(`${rota}/`);
}

/** Só de franquia: papel de franquia e nenhum papel da Yatta (nem o dono/Diretoria). */
export function ehSomenteFranquia(
  roles: readonly string[],
  acesso: FranquiaAcesso | null | undefined,
  ownerCLevel = false,
) {
  if (ownerCLevel || roles.some((role) => YATTA_ROLES.includes(role))) return false;
  if (acesso?.clevel) return false;
  return roles.includes("franchise_manager") || Boolean(acesso?.somenteFranquia);
}

/** A rota é interna da Yatta e a pessoa é só de franquia. */
export function rotaYattaBloqueadaParaFranquia(
  pathname: string,
  roles: readonly string[],
  acesso: FranquiaAcesso | null | undefined,
  ownerCLevel = false,
) {
  if (!ehSomenteFranquia(roles, acesso, ownerCLevel)) return false;
  const ocultas = acesso?.ocultarRotas?.length
    ? acesso.ocultarRotas
    : [...ROTAS_YATTA_OCULTAS_PARA_FRANQUIA];
  return ocultas.some((rota) => casaRota(pathname, rota));
}

/** Tira do menu os itens internos da Yatta para quem é só de franquia. */
export function filtrarNavParaFranquia<T extends { href: string }>(
  items: readonly T[],
  roles: readonly string[],
  acesso: FranquiaAcesso | null | undefined,
  ownerCLevel = false,
): T[] {
  return items.filter(
    (item) => !rotaYattaBloqueadaParaFranquia(item.href, roles, acesso, ownerCLevel),
  );
}

/** Para onde mandar quem é só de franquia ao cair numa área da Yatta. */
export function destinoDaFranquia(
  roles: readonly string[],
  acesso: FranquiaAcesso | null | undefined,
) {
  const telas = acesso?.telasFranquia ?? roles.includes("franchise_manager");
  const supervisor = acesso?.papel ? acesso.papel === "supervisor" : telas;
  return supervisor && telas ? "/franquia" : "/crm/vendas";
}

export function rotuloPapelFranquia(papel: FranquiaPapel | null | undefined) {
  if (papel === "supervisor") return "Supervisor";
  if (papel === "vendedor") return "Vendedor";
  return null;
}
