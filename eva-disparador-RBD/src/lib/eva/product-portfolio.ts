/**
 * The products the owner sees in the C-Level: one entry per product, one canonical
 * code each. The menu, the product tabs, the portfolio cards and the executive
 * overview all read this list, so a product can never show up twice or under two
 * names. Status and switches come from `public.eva_products` by code.
 *
 * Codes that are not here (GESTORFLOW, PRECIFICA_KM) stay in the database but are
 * not shown as products: GestorFlow is the engine behind Cruzeiro Life and Celomar,
 * and Precifica Km waits for the owner's decision.
 */
export const EVA_PORTFOLIO_PRODUCTS = [
  {
    code: "MOBIMEDICAL",
    name: "MobiMedical",
    href: "/produtos/mobimedical",
    description: "Telemedicina",
    keywords: ["mobimedical", "telemedicina", "clínica", "paciente"],
  },
  {
    code: "MOBIPEDIDOS",
    name: "MobiPedidos",
    href: "/produtos/mobipedidos",
    description: "Cardápio digital e pedidos",
    keywords: ["mobipedidos", "cardápio", "cardapio", "pedidos", "restaurante"],
  },
  {
    code: "FREEMOBI",
    name: "FreeMobi",
    href: "/produtos/freemobi",
    description: "Produto e operação",
    keywords: ["freemobi"],
  },
  {
    code: "CRUZEIRO_LIFE",
    name: "Cruzeiro Life",
    href: "/produtos/cruzeiro-life",
    description: "Plano de assistência funeral",
    keywords: ["cruzeiro", "cruzeiro life", "luto", "funeral"],
  },
  {
    code: "ACADEMY",
    name: "Academy",
    href: "/produtos/academy",
    description: "Treinamento e certificação de vendedores",
    keywords: ["academy", "treinamento", "curso", "certificação", "trilha"],
  },
] as const;

export type EvaPortfolioProduct = (typeof EVA_PORTFOLIO_PRODUCTS)[number];
export type EvaPortfolioProductCode = EvaPortfolioProduct["code"];

export const EVA_PORTFOLIO_PRODUCT_CODES = EVA_PORTFOLIO_PRODUCTS.map(
  (product) => product.code,
) as readonly EvaPortfolioProductCode[];

/**
 * Old or alternative spellings still found in data and links. Mirrors
 * `private.eva_product_code_aliases` in the database.
 */
export const EVA_PRODUCT_CODE_ALIASES: Readonly<Record<string, string>> = {
  CARDAPIO_DIGITAL: "MOBIPEDIDOS",
  PRECIFICAKM: "PRECIFICA_KM",
};

export function canonicalEvaProductCode(code: string) {
  const upper = code.trim().toUpperCase();
  return EVA_PRODUCT_CODE_ALIASES[upper] ?? upper;
}

export function getEvaPortfolioProduct(code: string) {
  const canonical = canonicalEvaProductCode(code);
  return EVA_PORTFOLIO_PRODUCTS.find((product) => product.code === canonical);
}

/**
 * Cruzeiro Life runs on the GestorFlow tenant of Luto Cruzeiro do Sul. The product record
 * (`eva_products.metadata`) says which tenant and which external effects are on; anything
 * missing reads as not informed or off, never as on.
 */
export function cruzeiroLifeFacts(metadata: Record<string, unknown> | null | undefined) {
  const record = (value: unknown) =>
    value && typeof value === "object" ? (value as Record<string, unknown>) : {};
  const gestor = record(metadata?.gestor);
  const effects = record(metadata?.externalEffects);
  const onOff = (value: unknown) => (value === true ? "Ligado" : "Desligado");
  return {
    company:
      typeof gestor.tenantSlug === "string"
        ? `GestorFlow · ${gestor.tenantSlug}`
        : "Ainda não informado",
    messages: onOff(effects.messages),
    billing: onOff(effects.billing),
    telemedicine: onOff(effects.telemedicine),
  };
}
