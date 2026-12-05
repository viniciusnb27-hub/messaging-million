import { defineTool } from "../runtime";
import { z } from "zod";
import { enforceMcpToolPolicy, invokeRpc } from "../supabase";

export default defineTool({
  name: "academy_snapshot",
  title: "Ler progresso da Academy",
  description:
    "Lê cursos, módulos, progresso e certificações da Academy para a empresa autorizada. Não matricula, não conclui aulas e não emite certificações.",
  inputSchema: {
    empresaId: z.string().uuid().describe("Empresa autorizada no contexto Supabase."),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: async ({ empresaId }, context) => {
    await enforceMcpToolPolicy(context, empresaId, "academy_snapshot");
    const result = await invokeRpc(context, "eva_academy_snapshot", {
      p_empresa_id: empresaId,
    });
    return {
      content: [{ type: "text", text: JSON.stringify(result) }],
      structuredContent: result,
    };
  },
});
