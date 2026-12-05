import { GoogleBusinessPanel } from "./GoogleBusinessPanel";

/**
 * Corpo do card “Google Business” da tela de Integrações (/admin/integracoes). O selo Ligado/Desligado
 * e o resumo ficam no painel. O registro do card no catálogo é da sessão dona de integration-catalog.ts.
 */
export function GoogleBusinessCard() {
  return (
    <div data-testid="google-business-card">
      <GoogleBusinessPanel />
    </div>
  );
}
