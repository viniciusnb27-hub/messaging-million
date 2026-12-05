import type { ReactNode } from "react";
import {
  Boxes,
  GraduationCap,
  ServerCog,
  HeartPulse,
  Shield,
  Store,
  UtensilsCrossed,
  type LucideIcon,
} from "lucide-react";
import {
  DomainWorkspaceShell,
  type DomainNavigationItem,
} from "@/components/eva/DomainWorkspaceShell";
import { EVA_PORTFOLIO_PRODUCTS, type EvaPortfolioProductCode } from "@/lib/eva/product-portfolio";

const PRODUCT_ICONS: Record<EvaPortfolioProductCode, LucideIcon> = {
  MOBIMEDICAL: HeartPulse,
  MOBIPEDIDOS: UtensilsCrossed,
  FREEMOBI: Store,
  CRUZEIRO_LIFE: Shield,
  ACADEMY: GraduationCap,
};

/**
 * Products are their own executive space; they never borrow the company menu.
 * One tab per product: MobiMedical plans and clinic open inside the MobiMedical tab.
 */
export const PRODUCTS_WORKSPACE_NAVIGATION: readonly DomainNavigationItem[] = [
  { label: "Portfólio", href: "/produtos", icon: Boxes },
  {
    label: "Clientes e instâncias",
    href: "/produtos/instancias",
    icon: ServerCog,
    moduleKey: "products.instances",
  },
  ...EVA_PORTFOLIO_PRODUCTS.map((product) => ({
    label: product.name,
    href: product.href,
    icon: PRODUCT_ICONS[product.code],
  })),
];

export function ProductsWorkspaceShell({ children }: { children: ReactNode }) {
  return (
    <DomainWorkspaceShell label="Produtos" items={PRODUCTS_WORKSPACE_NAVIGATION}>
      {children}
    </DomainWorkspaceShell>
  );
}
