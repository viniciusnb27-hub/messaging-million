import { readFileSync } from "node:fs";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  agentsToShow,
  canAskRewrite,
  powerButtonLabel,
  powerConfirmText,
  powerLastLabel,
} from "@/lib/eva/agents-natural";
import { AgentPowerButton, PromptAssistant } from "@/components/agents/AgentNaturalEditor";

const mocks = vi.hoisted(() => ({
  rewrite: vi.fn(),
  power: vi.fn(),
}));

vi.mock("@/lib/eva/agents-natural", async (importOriginal) => {
  const original = await importOriginal<typeof import("@/lib/eva/agents-natural")>();
  return { ...original, requestPromptRewrite: mocks.rewrite, setAgentPower: mocks.power };
});
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));

describe("lista e textos", () => {
  it("com a flag mostra todos, inclusive desligados e aposentados", () => {
    const list = [{ status: "active" }, { status: "paused" }, { status: "inactive" }];
    expect(agentsToShow(list, true)).toHaveLength(3);
    expect(agentsToShow(list, false)).toHaveLength(2);
  });

  it("o texto de ligar agente de venda diz que a Fila de disparos segue pausada", () => {
    const text = powerConfirmText("prospecting", true);
    expect(text.body).toContain("NÃO dispara");
    expect(text.body).toContain("Fila de disparos continua pausada");
    expect(powerButtonLabel(false)).toBe("Ligar");
    expect(powerButtonLabel(true)).toBe("Desligar");
  });

  it("mostra quem e quando ligou", () => {
    const label = powerLastLabel({ turnedOn: true, at: "2026-10-29T12:00:00Z", byName: "Ana" });
    expect(label).toContain("Ligado por Ana");
    expect(powerLastLabel(undefined)).toBeNull();
  });

  it("o pedido precisa de texto de 5 a 1000 letras", () => {
    expect(canAskRewrite("curto", false)).toBe(true);
    expect(canAskRewrite("ab", false)).toBe(false);
    expect(canAskRewrite("fale mais curto", true)).toBe(false);
  });
});

describe("Ligar/Desligar", () => {
  beforeEach(() => {
    mocks.power.mockReset();
    mocks.power.mockResolvedValue(undefined);
  });
  afterEach(() => cleanup());

  it("só liga depois da confirmação", async () => {
    const onChanged = vi.fn();
    render(
      <AgentPowerButton
        empresaId="e1"
        agentId="a1"
        type="prospecting"
        on={false}
        last={undefined}
        onChanged={onChanged}
      />,
    );
    fireEvent.click(screen.getByTestId("agent-power-button"));
    expect(mocks.power).not.toHaveBeenCalled();
    fireEvent.click(await screen.findByText("Sim, ligar"));
    await waitFor(() => expect(mocks.power).toHaveBeenCalledWith("e1", "a1", true));
    await waitFor(() => expect(onChanged).toHaveBeenCalledWith(true));
  });
});

describe("Diga o que quer mudar", () => {
  beforeEach(() => {
    mocks.rewrite.mockReset();
    mocks.rewrite.mockResolvedValue("Texto novo e curto.");
  });
  afterEach(() => cleanup());

  it("mostra antes x depois e só passa o texto ao editor quando o dono aceita", async () => {
    const onUse = vi.fn();
    render(
      <PromptAssistant
        empresaId="e1"
        agentId="a1"
        currentPrompt="Texto antigo e comprido."
        onUse={onUse}
      />,
    );
    fireEvent.change(screen.getByLabelText(/Diga o que quer mudar/), {
      target: { value: "fale mais curto" },
    });
    fireEvent.click(screen.getByText("Sugerir novo texto"));
    await screen.findByTestId("prompt-before-after");
    expect(screen.getByText("Texto antigo e comprido.")).toBeTruthy();
    expect(screen.getByText("Texto novo e curto.")).toBeTruthy();
    expect(onUse).not.toHaveBeenCalled();
    fireEvent.click(screen.getByText("Usar este texto"));
    expect(onUse).toHaveBeenCalledWith("Texto novo e curto.");
  });
});

describe("contrato do banco e da função", () => {
  it("migration: RLS ligada, DEFINER fechada para anon e flag desligada", () => {
    const sql = readFileSync(
      "supabase/migrations/20261031241900_eva_agentes_ligar_desligar.sql",
      "utf8",
    );
    expect(sql).toContain("enable row level security");
    expect(sql).toContain("'eva.agentes_editor_natural', false");
    expect(sql).toContain(
      "revoke all on function public.eva_agent_set_power(uuid, uuid, boolean) from public, anon;",
    );
    expect(sql).toContain("eva_command_actor_is_clevel");
    expect(sql).toContain("'eva.agentes_editor_natural'), false) then");
    expect(sql).toContain("where a.id = p_agent and a.empresa_id = p_empresa");
    expect(sql).not.toMatch(/agent_devices|blast|campaign/i);
  });

  it("a função de reescrita só propõe: não grava em agents", () => {
    const fn = readFileSync("supabase/functions/eva-agent-prompt-rewrite/index.ts", "utf8");
    expect(fn).toContain("eva_c_level_required");
    // A flag é conferida no servidor antes de qualquer chamada ao provedor de IA.
    const flagAt = fn.indexOf('"eva.agentes_editor_natural"');
    const flagCheckAt = fn.indexOf("agentEditorNaturalFlagOn(flagStatus)");
    expect(flagAt).toBeGreaterThan(-1);
    expect(flagCheckAt).toBeGreaterThan(-1);
    expect(flagCheckAt).toBeLessThan(fn.indexOf("api.openai.com"));
    expect(fn).not.toMatch(/\.(update|insert|upsert|delete)\(/);
  });
});
