import type { PlatformModule } from "@yatta/tenant-config";
import { CRUZEIRO_LIFE_PRODUCT_CODE } from "../../../lib/portfolio-profile";

/**
 * O painel da carteira funerária aparece só para a Cruzeiro do Sul (produto
 * CRUZEIRO_LIFE) ou para quem tem o módulo funeral_assistance. Telemedicina
 * sozinha não basta: não há famílias nem contratos de plano para importar.
 */
export function showLutoImport(
  hasModule: (module: PlatformModule) => boolean,
  commercialProductCode?: string,
): boolean {
  return commercialProductCode === CRUZEIRO_LIFE_PRODUCT_CODE || hasModule("funeral_assistance");
}
