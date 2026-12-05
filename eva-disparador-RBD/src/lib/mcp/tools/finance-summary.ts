import { defineTool } from "../runtime";
import { z } from "zod";
import { enforceMcpToolPolicy, invokeRpc } from "../supabase";

export default defineTool({
  name: "finance_summary",
  title: "Ler inteligência financeira",
  description:
    "Lê a projeção financeira governada para uma empresa, produto, cenário e mês. É somente leitura e não cria lançamento, payout, pagamento ou liquidação.",
  inputSchema: {
    empresaId: z.string().uuid().describe("Empresa autorizada no contexto Supabase."),
    productKey: z.string().trim().max(120).nullable().optional(),
    scenario: z.enum(["base", "upside", "downside", "stress"]).default("base"),
    periodMonth: z
      .string()
      .regex(/^\d{4}-\d{2}$/)
      .describe("Mês no formato YYYY-MM."),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: async ({ empresaId, productKey, scenario, periodMonth }, context) => {
    await enforceMcpToolPolicy(context, empresaId, "finance_summary");
    const result = await invokeRpc(context, "eva_financial_intelligence_summary", {
      p_empresa_id: empresaId,
      p_product_key: productKey ?? null,
      p_scenario_code: scenario,
      p_period_month: periodMonth,
    });
    return {
      content: [{ type: "text", text: JSON.stringify(result) }],
      structuredContent: result,
    };
  },
});
