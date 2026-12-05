import type { Seller } from "@/lib/types";
import { getLeadAccess, getNextBestAction } from "@/lib/rules/scoring";

export const sellerService = {
  getSnapshot(seller: Seller) {
    const access = getLeadAccess(seller);
    return {
      seller,
      access,
      nextBestAction: getNextBestAction(seller),
    };
  },
};
