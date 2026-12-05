import type { PlatformModule } from "@yatta/tenant-config";

/**
 * Perfil das telas compartilhadas de Clientes, Contratos e Financeiro.
 *
 * - `FUNERAL`: Cruzeiro do Sul (produto CRUZEIRO_LIFE) ou tenant com planos
 *   funerários ou telemedicina. Mantém as telas de famílias, benefícios e faturas.
 * - `VEHICLES`: venda e/ou locação de veículos (Celomar).
 * - `GENERIC`: contratos e recebíveis genéricos (imóveis, cobranças avulsas).
 *
 * O padrão é a carteira genérica; o conteúdo funerário só aparece com os
 * módulos `funeral_assistance` ou `telemedicine` ou no produto CRUZEIRO_LIFE.
 */
export type PortfolioProfile = "FUNERAL" | "VEHICLES" | "GENERIC";

export const CRUZEIRO_LIFE_PRODUCT_CODE = "CRUZEIRO_LIFE";

/**
 * Empresa de planos (regra do dono): a Cruzeiro do Sul (produto CRUZEIRO_LIFE)
 * ou quem tem os módulos funeral_assistance ou telemedicine. Patrimônio
 * (assets) não conta.
 */
export function isPlanCompany(
  hasModule: (module: PlatformModule) => boolean,
  commercialProductCode?: string,
): boolean {
  return (
    commercialProductCode === CRUZEIRO_LIFE_PRODUCT_CODE ||
    hasModule("funeral_assistance") ||
    hasModule("telemedicine")
  );
}

export function resolvePortfolioProfile(
  hasModule: (module: PlatformModule) => boolean,
  commercialProductCode?: string,
): PortfolioProfile {
  if (isPlanCompany(hasModule, commercialProductCode)) return "FUNERAL";
  if (hasModule("vehicle_sales") || hasModule("vehicle_rentals")) return "VEHICLES";
  return "GENERIC";
}

/** Só dígitos e letras (CNPJ alfanumérico), em maiúsculas. */
export function normalizeIdentifier(value: string): string {
  return value.replace(/[^0-9A-Za-z]/g, "").toUpperCase();
}

export function digitsOnly(value: string): string {
  return value.replace(/\D/g, "");
}

/** CPF ou CNPJ mascarado, mostrando só os 2 últimos caracteres (como nos dados demonstrativos). */
export function maskIdentifier(identifier: string): string {
  const normalized = normalizeIdentifier(identifier);
  if (normalized.length === 11) return `***.***.***-${normalized.slice(-2)}`;
  if (normalized.length === 14) return `**.***.***/****-${normalized.slice(-2)}`;
  return normalized ? `***${normalized.slice(-2)}` : "—";
}

export function maskPhone(phone: string): string {
  const digits = digitsOnly(phone);
  if (digits.length < 10) return digits ? `***${digits.slice(-2)}` : "—";
  const area = digits.slice(0, 2);
  return digits.length === 11
    ? `(${area}) 9****-${digits.slice(-4)}`
    : `(${area}) ${digits[2]}***-${digits.slice(-4)}`;
}
