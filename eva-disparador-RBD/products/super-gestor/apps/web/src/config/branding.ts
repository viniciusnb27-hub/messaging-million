import type { PlatformModule, TenantConfig } from "@yatta/tenant-config";

type Branding = TenantConfig["branding"];

function channel(hex: string, offset: number): number {
  const value = Number.parseInt(hex.slice(offset, offset + 2), 16) / 255;
  return value <= 0.03928 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
}

/** Luminância relativa (WCAG) de uma cor #RRGGBB. */
export function relativeLuminance(hex: string): number {
  const normalized = /^#[0-9a-f]{6}$/i.test(hex) ? hex : "#000000";
  return (
    0.2126 * channel(normalized, 1) +
    0.7152 * channel(normalized, 3) +
    0.0722 * channel(normalized, 5)
  );
}

/** Cor de texto legível (branco ou azul-marinho) sobre a cor informada. */
export function readableTextColor(background: string): "#ffffff" | "#101a2e" {
  const luminance = relativeLuminance(background);
  const contrastWithWhite = 1.05 / (luminance + 0.05);
  const contrastWithNavy = (luminance + 0.05) / (relativeLuminance("#101a2e") + 0.05);
  return contrastWithWhite >= contrastWithNavy ? "#ffffff" : "#101a2e";
}

/** Iniciais do parceiro para o selo da marca quando não há logo. */
export function brandInitials(shortName: string): string {
  const words = shortName
    .normalize("NFD")
    .replace(/\p{Diacritic}/gu, "")
    .split(/[^A-Za-z0-9]+/)
    .filter(Boolean);
  if (words.length === 0) return "YT";
  if (words.length === 1) return words[0].slice(0, 2).toUpperCase();
  return words
    .slice(0, 2)
    .map((word) => word.charAt(0).toUpperCase())
    .join("");
}

/** Título da aba: "<página> · <parceiro>", ou o nome do produto na página inicial. */
export function documentTitle(
  branding: Pick<Branding, "productName" | "shortName">,
  page?: string,
) {
  const trimmed = page?.trim();
  if (!trimmed || trimmed === branding.shortName || trimmed === branding.productName) {
    return branding.productName;
  }
  return `${trimmed} · ${branding.shortName}`;
}

function upsertHeadElement<T extends HTMLElement>(selector: string, create: () => T): T {
  const existing = document.head.querySelector<T>(selector);
  if (existing) return existing;
  const element = create();
  document.head.append(element);
  return element;
}

/** Aplica cores, ícone, cor do navegador e descrição do parceiro ao documento. */
export function applyTenantBranding(branding: Branding, description?: string) {
  const root = document.documentElement;
  root.classList.add("light");
  root.style.setProperty("--tenant-primary", branding.primaryColor);
  root.style.setProperty("--tenant-secondary", branding.secondaryColor);
  root.style.setProperty("--tenant-accent", branding.accentColor);
  root.style.setProperty("--tenant-background", branding.backgroundColor);
  root.style.setProperty("--tenant-on-primary", readableTextColor(branding.primaryColor));
  root.style.setProperty("--tenant-on-secondary", readableTextColor(branding.secondaryColor));
  document.title = branding.productName;

  const themeColor = upsertHeadElement('meta[name="theme-color"]', () => {
    const meta = document.createElement("meta");
    meta.name = "theme-color";
    return meta;
  });
  themeColor.content = branding.primaryColor;

  if (description) {
    const meta = upsertHeadElement<HTMLMetaElement>('meta[name="description"]', () => {
      const element = document.createElement("meta");
      element.name = "description";
      return element;
    });
    meta.content = description;
  }

  if (branding.faviconUrl) {
    const icon = upsertHeadElement<HTMLLinkElement>('link[rel="icon"]', () => {
      const link = document.createElement("link");
      link.rel = "icon";
      return link;
    });
    icon.href = branding.faviconUrl;
  }
}

/** Resumo do que o parceiro gerencia, a partir dos módulos ligados. */
export function loginTagline(hasModule: (module: PlatformModule) => boolean): string {
  if (hasModule("vehicle_sales") || hasModule("vehicle_rentals")) {
    return "Gestão de veículos, contratos, cobranças e recebíveis.";
  }
  if (hasModule("funeral_assistance") || hasModule("telemedicine")) {
    return "Gestão de clientes, contratos, financeiro e benefícios.";
  }
  if (hasModule("property_leases")) return "Gestão de imóveis, contratos e recebíveis.";
  return "Gestão de clientes, contratos e recebíveis.";
}

/** Descrição da página (meta description) a partir do nome e dos módulos do parceiro. */
export function tenantDescription(
  productName: string,
  hasModule: (module: PlatformModule) => boolean,
): string {
  return `${productName}. ${loginTagline(hasModule)}`;
}
