/**
 * Telas da franquia (Trem 50 / F50-J). Só apresentação: tudo atrás da flag
 * `eva.franquia_telas_unificadas` (desligada). Com a flag desligada nada muda.
 * RLS e RPC continuam sendo a autoridade; isto só arruma o que a pessoa vê.
 */
export const FLAG_FRANQUIA_TELAS = "eva.franquia_telas_unificadas";

/** Meta padrão de cada vendedor da franquia: R$ 5.000 (em centavos). */
export const META_VENDEDOR_PADRAO_CENTS = 500_000;

/**
 * Telas que viram uma só para quem é da franquia. A rota antiga leva à tela única; o menu
 * troca o endereço e some com o item repetido.
 */
export const ROTAS_FRANQUIA_UNIFICADAS: Readonly<Record<string, string>> = {
  // Clientes: uma tela só (a carteira do CRM). /supervisao/clientes fica como está: o gate GES-07
  // do ProtectedRoute bloquearia o /crm/clientes para quem só tem o papel de supervisor.
  "/franquia/clientes": "/crm/clientes",
  // Comissão e Financeiro: uma tela só.
  "/franquia/comissao": "/franquia/financeiro",
};

/** Itens que a franquia não usa e saem do menu (a rota continua existindo). */
export const ROTAS_FORA_DO_MENU_DA_FRANQUIA: readonly string[] = [
  "/franquia/bi",
  "/crm/aquisicao",
  "/crm/lead-vault",
  "/crm/parceiros",
  "/campaigns",
];

const semQuery = (href: string) => {
  const path = href.split(/[?#]/, 1)[0] ?? href;
  return path.length > 1 ? path.replace(/\/+$/, "") : path;
};

export function destinoUnificado(href: string): string | null {
  return ROTAS_FRANQUIA_UNIFICADAS[semQuery(href)] ?? null;
}

export function foraDoMenuDaFranquia(href: string): boolean {
  const path = semQuery(href);
  return ROTAS_FORA_DO_MENU_DA_FRANQUIA.some(
    (rota) => path === rota || path.startsWith(`${rota}/`),
  );
}

/**
 * Menu da franquia com as telas unificadas: troca o endereço das telas repetidas, tira o que a
 * franquia não usa e não deixa o mesmo destino aparecer duas vezes. Ordem original preservada.
 */
export function aplicarTelasUnificadasNoMenu<T extends { href: string }>(items: readonly T[]): T[] {
  const vistos = new Set<string>();
  const saida: T[] = [];
  for (const item of items) {
    if (foraDoMenuDaFranquia(item.href)) continue;
    const destino = destinoUnificado(item.href);
    const novo = destino ? ({ ...item, href: destino } as T) : item;
    const chave = semQuery(novo.href);
    if (vistos.has(chave)) continue;
    vistos.add(chave);
    saida.push(novo);
  }
  return saida;
}

// ── Meta ─────────────────────────────────────────────────────────────────────────────────────

/**
 * Meta do vendedor: a que a gestão definiu, senão a padrão de R$ 5.000 (nunca "Sem meta" para
 * quem é vendedor de franquia). MEI sem meta fica de fora na tela de comissão, não aqui.
 */
export function metaDoVendedorCents(
  metaDefinidaCents: number | null | undefined,
  padraoCents: number = META_VENDEDOR_PADRAO_CENTS,
): number {
  return metaDefinidaCents && metaDefinidaCents > 0 ? metaDefinidaCents : padraoCents;
}

/**
 * Meta da franquia = nº de vendedores ativos (a supervisora que vende entra na conta) × meta
 * padrão. Metas individuais definidas pela gestão substituem o padrão só daquela pessoa.
 */
export function metaDaFranquiaCents(
  vendedoresAtivos: ReadonlyArray<{ metaDefinidaCents?: number | null }> | number,
  padraoCents: number = META_VENDEDOR_PADRAO_CENTS,
): number {
  if (typeof vendedoresAtivos === "number") {
    return Math.max(0, Math.floor(vendedoresAtivos)) * padraoCents;
  }
  return vendedoresAtivos.reduce(
    (total, vendedor) => total + metaDoVendedorCents(vendedor.metaDefinidaCents, padraoCents),
    0,
  );
}

export function percentualDaMeta(realizadoCents: number, metaCents: number): number | null {
  if (!(metaCents > 0)) return null;
  return Math.round((realizadoCents / metaCents) * 1000) / 10;
}

// ── Nome comercial do plano ──────────────────────────────────────────────────────────────────

const NOMES_COMERCIAIS: Readonly<Record<string, string>> = {
  INDIVIDUAL: "Individual",
  DUAL: "Duplo",
  FAMILY: "Familiar",
  FAMILY_PLUS_1: "Familiar + 1 pessoa",
  FAMILY_PLUS_2: "Familiar + 2 pessoas",
  COMPANY_1: "Empresa 1 vida",
  COMPANY_2: "Empresa 2 vidas",
  COMPANY_3: "Empresa 3 vidas",
  COMPANY_4: "Empresa 4 vidas",
  COMPANY_LIVES: "Empresa",
};

/** Nome que o vendedor entende; código interno desconhecido vira texto legível, nunca o código cru. */
export function nomeComercialDoPlano(code: string | null | undefined): string {
  const chave = (code ?? "").trim().toUpperCase();
  if (!chave) return "Plano";
  const conhecido = NOMES_COMERCIAIS[chave];
  if (conhecido) return conhecido;
  const empresa = /^COMPANY_(\d+)$/.exec(chave);
  if (empresa) return `Empresa ${empresa[1]} ${empresa[1] === "1" ? "vida" : "vidas"}`;
  const mais = /^FAMILY_PLUS_(\d+)$/.exec(chave);
  if (mais) return `Familiar + ${mais[1]} ${mais[1] === "1" ? "pessoa" : "pessoas"}`;
  const texto = chave.toLowerCase().replace(/_/g, " ");
  return texto.charAt(0).toUpperCase() + texto.slice(1);
}

// ── Tabela de preços (antiga "Vender") ───────────────────────────────────────────────────────

export type PlanoDaTabela = { planCode: string; amountCents: number; totalLives: number };

const porVidasEPreco = (a: PlanoDaTabela, b: PlanoDaTabela) =>
  a.totalLives - b.totalLives ||
  a.amountCents - b.amountCents ||
  a.planCode.localeCompare(b.planCode);

/**
 * Dois blocos de consulta: Pessoa física (Individual, Dual, Familiar, Família+) e Empresa
 * (COMPANY_*), cada um em ordem crescente de vidas. Os preços vêm do que for passado (produto
 * MobiMedical); nenhum valor fixo aqui. Plano igual em PF e Empresa aparece nos dois blocos.
 */
export function agruparTabelaDePrecos(planos: readonly PlanoDaTabela[]) {
  const empresa = planos.filter((p) => /^COMPANY_/i.test(p.planCode)).sort(porVidasEPreco);
  const pessoaFisica = planos.filter((p) => !/^COMPANY_/i.test(p.planCode)).sort(porVidasEPreco);
  const repetidos = pessoaFisica.flatMap((pf) =>
    empresa
      .filter((e) => e.totalLives === pf.totalLives && e.amountCents === pf.amountCents)
      .map((e) => [pf.planCode, e.planCode] as const),
  );
  return { pessoaFisica, empresa, repetidos };
}
