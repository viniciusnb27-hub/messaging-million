import { describe, expect, it } from "vitest";
import { resolveModularAgentPrompt } from "../../supabase/functions/_shared/modular-agent-prompt";

const baseInput = {
  legacyPrompt: "prompt legado preservado",
  commonBase: "Base comum",
  leadStageId: "discovery",
  stageBlocks: { discovery: "Bloco de descoberta" },
  agentId: "agent-2",
  eligibleAgentId: "agent-2",
  conversationId: "conversation-123",
};

describe("resolveModularAgentPrompt", () => {
  it("seleciona o bloco correspondente à etapa do CRM", () => {
    const result = resolveModularAgentPrompt({
      ...baseInput,
      flagEnabled: true,
      rolloutPercent: 100,
    });

    expect(result.selected).toBe(true);
    expect(result.effectivePrompt).toBe("Base comum\n\nBloco de descoberta");
    expect(result.reason).toBe("selected");
  });

  it("preserva o prompt antigo quando a flag está ausente ou desligada", () => {
    const result = resolveModularAgentPrompt(baseInput);

    expect(result.selected).toBe(false);
    expect(result.effectivePrompt).toBe(baseInput.legacyPrompt);
    expect(result.reason).toBe("flag_off");
  });

  it("compara o candidato em modo sombra sem selecioná-lo para envio", () => {
    const result = resolveModularAgentPrompt({
      ...baseInput,
      flagEnabled: true,
      rolloutPercent: 100,
      shadowMode: true,
    });

    expect(result.candidatePrompt).toBe("Base comum\n\nBloco de descoberta");
    expect(result.effectivePrompt).toBe(baseInput.legacyPrompt);
    expect(result.selected).toBe(false);
    expect(result.reason).toBe("shadow_mode");
  });

  it("mantém o prompt antigo para etapa sem bloco aprovado", () => {
    const result = resolveModularAgentPrompt({
      ...baseInput,
      leadStageId: "unknown-stage",
      flagEnabled: true,
      rolloutPercent: 100,
    });

    expect(result.candidatePrompt).toBeNull();
    expect(result.effectivePrompt).toBe(baseInput.legacyPrompt);
    expect(result.reason).toBe("missing_stage_block");
  });

  it("restringe a seleção ao agente elegível e ao percentual configurado", () => {
    const wrongAgent = resolveModularAgentPrompt({
      ...baseInput,
      flagEnabled: true,
      rolloutPercent: 100,
      agentId: "other-agent",
    });
    const zeroPercent = resolveModularAgentPrompt({
      ...baseInput,
      flagEnabled: true,
      rolloutPercent: 0,
    });

    expect(wrongAgent.reason).toBe("not_eligible_agent");
    expect(wrongAgent.effectivePrompt).toBe(baseInput.legacyPrompt);
    expect(zeroPercent.reason).toBe("outside_rollout");
    expect(zeroPercent.effectivePrompt).toBe(baseInput.legacyPrompt);
  });
});
