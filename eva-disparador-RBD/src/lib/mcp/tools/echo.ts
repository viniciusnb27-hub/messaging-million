import { defineTool } from "../runtime";
import { z } from "zod";
import { enforceMcpToolPolicy } from "../supabase";

export default defineTool({
  name: "echo",
  title: "Echo",
  description: "Echo the input text back to the caller. Useful for verifying MCP connectivity.",
  inputSchema: {
    empresaId: z.string().uuid().describe("Empresa autorizada no contexto Supabase."),
    text: z.string().min(1).describe("Text to echo back."),
  },
  annotations: { readOnlyHint: true, idempotentHint: true, openWorldHint: false },
  handler: async ({ empresaId, text }, context) => {
    await enforceMcpToolPolicy(context, empresaId, "echo");
    return { content: [{ type: "text", text }] };
  },
});
