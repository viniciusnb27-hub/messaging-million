import {
  VENDER_PRODUCT_CODES,
  VENDER_PRODUCT_LABEL,
  type ProductAvailability,
  type SaleProductAdapter,
  type VenderProductCode,
} from "./contract";
import { genericProductAdapter } from "./adapters/generic";
import { mobimedicalAdapter } from "./adapters/mobimedical";

export {
  customerNotice,
  nextStepText,
  paymentOfProposal,
  type BillingChoice,
  type QuoteInputWithBilling,
  type QuoteResultExt,
  type SaveProposalInputExt,
} from "./adapters/shared";

/**
 * Ponto único de entrada do modo vendedor para vender um produto. A tela nunca chama a RPC de
 * um produto direto: pede o adaptador pelo código. Preço, plano e regra são do servidor.
 */

export function getAdapter(code: VenderProductCode): SaleProductAdapter {
  return code === "MOBIMEDICAL" ? mobimedicalAdapter : genericProductAdapter(code);
}

export type SellableProduct = {
  code: VenderProductCode;
  label: string;
  availability: ProductAvailability;
};

/** Todos os produtos do portfólio com a disponibilidade para esta empresa (nunca lança). */
export async function listSellableProducts(empresaId: string): Promise<SellableProduct[]> {
  return Promise.all(
    VENDER_PRODUCT_CODES.map(async (code) => {
      const label = VENDER_PRODUCT_LABEL[code];
      try {
        return { code, label, availability: await getAdapter(code).availability(empresaId) };
      } catch {
        return {
          code,
          label,
          availability: {
            available: false,
            reason: "blocked",
            message: `Não foi possível conferir a venda do ${label} agora. Tente de novo.`,
          } satisfies ProductAvailability,
        };
      }
    }),
  );
}
