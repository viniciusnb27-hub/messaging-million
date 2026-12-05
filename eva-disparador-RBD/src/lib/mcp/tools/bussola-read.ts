import { defineTool } from "../runtime";
import { z } from "zod";
import { enforceMcpToolPolicy, invokeRpc } from "../supabase";

export default defineTool({
  name: "bussola_read",
  title: "Consultar a Bússola",
  description:
    "Lê fatos, decisões, metas, pendências, riscos e ideias vigentes, dentro do nível de quem autenticou. Somente leitura.",
  inputSchema: {
    empresaId: z.string().uuid().describe("Empresa autorizada no contexto Supabase."),
    kind: z
      .enum(["fact", "decision", "goal", "pending", "risk", "idea"])
      .optional()
      .describe("Tipo de registro."),
    search: z.string().trim().min(2).max(200).optional().describe("Texto a procurar."),
    limit: z.number().int().min(1).max(200).optional().describe("Quantidade máxima de registros."),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: async ({ empresaId, kind, search, limit }, context) => {
    await enforceMcpToolPolicy(context, empresaId, "bussola_read");
    const result = await invokeRpc(context, "eva_bussola_ai_read", {
      p_empresa: empresaId,
      p_kind: kind ?? null,
      p_search: search ?? null,
      p_limit: limit ?? 50,
    });
    return {
      content: [{ type: "text", text: JSON.stringify(result) }],
      structuredContent: result,
    };
  },
});
