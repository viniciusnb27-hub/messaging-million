/**
 * Produtos que têm nota de afinidade na Base de Leads (MobiMedical primeiro; os outros já têm lugar).
 * Sem dependência de servidor: o navegador e o servidor usam a mesma lista.
 */
export const AFFINITY_PRODUCTS = ["mobimedical", "freemobi", "mobipedidos", "cruzeiro_do_sul"];

export const AFFINITY_PRODUCT_LABEL: Record<string, string> = {
  mobimedical: "MobiMedical",
  freemobi: "FreeMobi",
  mobipedidos: "Cardápio Digital",
  cruzeiro_do_sul: "Cruzeiro do Sul",
};

/** Chave do produto da campanha para a Base de Leads, ou undefined se não tem nota de afinidade. */
export function affinityProductFor(productKey: string | null | undefined): string | undefined {
  const key = (productKey ?? "")
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "");
  const canonical = key === "cardapio_digital" ? "mobipedidos" : key;
  return AFFINITY_PRODUCTS.includes(canonical) ? canonical : undefined;
}
