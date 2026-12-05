import type { ComponentType } from "react";

/**
 * PONTOS DE EXTENSÃO DAS OUTRAS FRENTES na página "Flow e Agentes".
 *
 * - Aba "Agentes" (W3): `registerFluxosAgentesTab(Componente)`. O componente recebe `empresaId`.
 * - Aba "Execuções" (W1): `registerFluxosExecucoesTab(Componente)`. Recebe `empresaId` e o
 *   `flowId` selecionado (ou null). Sem registro, a página mostra a lista padrão vinda do adaptador.
 *
 * Registre uma vez, num módulo importado pela página (ex.: `src/components/eva/fluxos/register.ts`).
 */
export type FluxosAgentesTabProps = { empresaId: string | null };
export type FluxosExecucoesTabProps = { empresaId: string | null; flowId: string | null };

let agentesTab: ComponentType<FluxosAgentesTabProps> | null = null;
let execucoesTab: ComponentType<FluxosExecucoesTabProps> | null = null;

export function registerFluxosAgentesTab(Component: ComponentType<FluxosAgentesTabProps>) {
  agentesTab = Component;
}

export function registerFluxosExecucoesTab(Component: ComponentType<FluxosExecucoesTabProps>) {
  execucoesTab = Component;
}

export function getFluxosAgentesTab() {
  return agentesTab;
}

export function getFluxosExecucoesTab() {
  return execucoesTab;
}

/** Só para testes. */
export function resetFluxosSlots() {
  agentesTab = null;
  execucoesTab = null;
}
