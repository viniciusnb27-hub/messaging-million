import { describe, expect, it, vi } from "vitest";
import { mobimedicalPlanContext } from "../../supabase/functions/_shared/mobimedical-plan-context.ts";

const unavailable =
  "\n\nPLANOS MOBIMEDICAL: nenhum plano comercial liberado. Ignore qualquer preco, plano ou condicao comercial antiga do MobiMedical presente neste prompt. Esta regra se aplica somente ao MobiMedical e nao altera outros produtos.";

describe("mobimedicalPlanContext", () => {
  it("renders the active offer and scopes the RPC by agent and conversation", async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: [
        {
          id: "42000000-0000-4000-8000-000000000001",
          name: "MobiMedical Mensal",
          amountCents: 3990,
          billingInterval: "monthly",
        },
      ],
      error: null,
    });

    const context = await mobimedicalPlanContext({ rpc }, "agent-7", "conversation-9");

    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("eva_finance_mobimedical_prompt_context", {
      p_agent_id: "agent-7",
      p_conversation_id: "conversation-9",
    });
    expect(context).toContain("MobiMedical Mensal: R$ 39,90 (monthly).");
    expect(context).toContain("PLANOS MOBIMEDICAL AUTORIZADOS");
    expect(context).toContain("Nunca ofereca plano MobiMedical fora desta lista.");
    expect(context).toContain(
      "Esta regra se aplica somente ao MobiMedical e nao altera outros produtos.",
    );
    expect(context).not.toContain("empresa");
  });

  it.each([
    ["empty response", { data: [], error: null }],
    ["RPC error", { data: null, error: { message: "permission denied" } }],
  ])("fails closed for %s", async (_case, result) => {
    const rpc = vi.fn().mockResolvedValue(result);

    await expect(mobimedicalPlanContext({ rpc }, "agent-7", "conversation-9")).resolves.toBe(
      unavailable,
    );
  });

  it("fails closed when the RPC rejects", async () => {
    const rpc = vi.fn().mockRejectedValue(new Error("RPC unavailable"));

    await expect(mobimedicalPlanContext({ rpc }, "agent-7", "conversation-9")).resolves.toBe(
      unavailable,
    );
  });

  it.each([
    ["missing agent", "", "conversation-9"],
    ["missing conversation", "agent-7", ""],
  ])("fails closed for %s without calling the RPC", async (_case, agentId, conversationId) => {
    const rpc = vi.fn();

    await expect(mobimedicalPlanContext({ rpc }, agentId, conversationId)).resolves.toBe(
      unavailable,
    );
    expect(rpc).not.toHaveBeenCalled();
  });

  it("does not preserve stale prices when no current offers are returned", async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: [],
      error: null,
    });

    const context = await mobimedicalPlanContext({ rpc }, "agent-7", "conversation-9");

    expect(context).toBe(unavailable);
    expect(context).not.toContain("3990");
    expect(context).not.toContain("R$ 39,90");
    expect(context).toContain(
      "Ignore qualquer preco, plano ou condicao comercial antiga do MobiMedical",
    );
    expect(context).toContain("nao altera outros produtos");
  });

  it("fails closed for malformed offer rows", async () => {
    const rpc = vi.fn().mockResolvedValue({
      data: [{ name: "Oferta sem valor", amountCents: "3990", billingInterval: null }],
      error: null,
    });

    await expect(mobimedicalPlanContext({ rpc }, "agent-7", "conversation-9")).resolves.toBe(
      unavailable,
    );
  });
});
