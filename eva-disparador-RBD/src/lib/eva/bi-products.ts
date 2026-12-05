import type { EvaClevelBiProduct } from "@/lib/eva/v11/read-models";

/** Os 3 produtos da EVA que o BI mostra lado a lado, na ordem da Diretoria. */
export const BI_PRODUCTS: Array<{ code: string; name: string }> = [
  { code: "MOBIMEDICAL", name: "MobiMedical" },
  { code: "MOBIPEDIDOS", name: "MobiPedidos" },
  { code: "FREEMOBI", name: "FreeMobi" },
];

export type BiProductCard = {
  code: string;
  name: string;
  /** "dados": tem número real. "preparacao": ainda não há contrato, cobrança nem uso. */
  state: "dados" | "preparacao";
  product: EvaClevelBiProduct | null;
};

/** Há algum número real do produto no período (zero só vale quando há movimento). */
export function productHasData(product: EvaClevelBiProduct | null | undefined): boolean {
  if (!product) return false;
  const money = [product.yattaRevenue, product.customerVolume].flatMap((m) =>
    m ? [m.billedCents, m.receivedCents, m.openCents, m.overdueCents] : [],
  );
  return (
    money.some((cents) => cents > 0) ||
    (product.activeContracts ?? 0) > 0 ||
    (product.newContracts ?? 0) > 0 ||
    (product.cancelledContracts ?? 0) > 0 ||
    (product.customers ?? 0) > 0 ||
    (product.usageQuantity ?? 0) > 0
  );
}

export function buildProductCards(products: EvaClevelBiProduct[]): BiProductCard[] {
  return BI_PRODUCTS.map(({ code, name }) => {
    const product = products.find((item) => item.productCode === code) ?? null;
    return { code, name, state: productHasData(product) ? "dados" : "preparacao", product };
  });
}

/** O que sobra fora dos 3 produtos (outros produtos e contratos sem produto), só quando há movimento. */
export function otherProductsSummary(products: EvaClevelBiProduct[]) {
  const shown = new Set(BI_PRODUCTS.map((item) => item.code));
  const others = products.filter((item) => !shown.has(item.productCode) && productHasData(item));
  if (!others.length) return null;
  return {
    receivedCents: others.reduce((sum, item) => sum + (item.yattaRevenue?.receivedCents ?? 0), 0),
    activeContracts: others.reduce((sum, item) => sum + (item.activeContracts ?? 0), 0),
    customers: others.reduce((sum, item) => sum + (item.customers ?? 0), 0),
  };
}
