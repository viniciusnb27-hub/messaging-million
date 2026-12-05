/**
 * Screens that still render demo data: Lead Vault (mock lead client) and the
 * infrastructure control page (LOCAL_DEMO fixtures). Production shows only real
 * data, so they stay hidden unless VITE_EVA_SHOW_DEMO_SCREENS=true (local
 * development) until real sources are wired.
 */
export const DEMO_SCREENS_ENABLED =
  String(import.meta.env.VITE_EVA_SHOW_DEMO_SCREENS ?? "false").trim() === "true";

export const DEMO_SCREEN_REDIRECTS = {
  "/crm/lead-vault": "/crm/clientes",
  "/sistema/infraestrutura": "/sistema",
} as const;

export function isDemoScreenHref(href: string): boolean {
  return !DEMO_SCREENS_ENABLED && href in DEMO_SCREEN_REDIRECTS;
}
