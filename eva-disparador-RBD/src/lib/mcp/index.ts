import academySnapshotTool from "./tools/academy-snapshot";
import bussolaReadTool from "./tools/bussola-read";
import echoTool from "./tools/echo";
import financeSummaryTool from "./tools/finance-summary";
import { trustedDataTools } from "./tools/trusted-data";
import { defineMcp } from "./runtime";

const supabaseUrl = (
  process.env.SUPABASE_URL?.trim() ||
  process.env.VITE_SUPABASE_URL?.trim() ||
  "https://cuzhggjtfamlhdvbzafj.supabase.co"
).replace(/\/+$/, "");

export default defineMcp({
  name: "eva-mcp",
  title: "EVA — Ecossistema de Vendas Autônomas",
  version: "0.3.0",
  instructions:
    "MCP autenticado da EVA. Use ferramentas somente de leitura para consultar inteligência financeira, dados confiáveis e progresso da Academy. Mutação, SQL genérico, pagamentos e efeitos externos não são expostos.",
  auth: {
    issuer: `${supabaseUrl}/auth/v1`,
    acceptedAudiences: ["authenticated"],
    jwksUri: `${supabaseUrl}/auth/v1/.well-known/jwks.json`,
  },
  tools: [echoTool, bussolaReadTool, financeSummaryTool, academySnapshotTool, ...trustedDataTools],
});
