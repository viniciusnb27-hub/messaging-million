/**
 * Cores do parceiro aplicadas à segunda via com contraste garantido (WCAG AA).
 * Se a cor do tenant não tiver contraste suficiente, usamos uma alternativa segura.
 */
import type { CSSProperties } from "react";

const SAFE_DARK = "#101A2E";
const WHITE = "#FFFFFF";

function channel(value: number): number {
  const normalized = value / 255;
  return normalized <= 0.03928 ? normalized / 12.92 : ((normalized + 0.055) / 1.055) ** 2.4;
}

export function relativeLuminance(hex: string): number {
  const match = /^#?([0-9a-f]{6})$/i.exec(hex.trim());
  if (!match?.[1]) return 0;
  const number = Number.parseInt(match[1], 16);
  const red = (number >> 16) & 0xff;
  const green = (number >> 8) & 0xff;
  const blue = number & 0xff;
  return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue);
}

export function contrastRatio(foreground: string, background: string): number {
  const first = relativeLuminance(foreground);
  const second = relativeLuminance(background);
  const [light, dark] = first > second ? [first, second] : [second, first];
  return (light + 0.05) / (dark + 0.05);
}

/** Branco ou azul-escuro, o que tiver mais contraste sobre o fundo. */
export function readableTextOn(background: string): string {
  return contrastRatio(WHITE, background) >= contrastRatio(SAFE_DARK, background)
    ? WHITE
    : SAFE_DARK;
}

/** A cor do parceiro se ela tiver contraste 4.5:1 sobre branco; senão, o azul-escuro padrão. */
export function textSafeOnWhite(color: string): string {
  return contrastRatio(color, WHITE) >= 4.5 ? color : SAFE_DARK;
}

export interface BrandInput {
  primaryColor: string;
  secondaryColor: string;
  accentColor: string;
  backgroundColor: string;
}

/** Variáveis CSS usadas por second-copy.css. */
export function brandStyle(branding: BrandInput): CSSProperties {
  const action = textSafeOnWhite(branding.secondaryColor);
  return {
    "--sc-brand": branding.primaryColor,
    "--sc-brand-text": readableTextOn(branding.primaryColor),
    "--sc-action": action,
    "--sc-action-text": readableTextOn(action),
    "--sc-accent": branding.accentColor,
    "--sc-background": branding.backgroundColor,
  } as CSSProperties;
}

/** Valores de exemplo ("A_DEFINIR") não aparecem para o cliente. */
export function publicContact(value: string | undefined): string | undefined {
  if (!value) return undefined;
  return /A_DEFINIR|exemplo|example/i.test(value) ? undefined : value;
}
