import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { EVA_MCP_TOOL_CATALOG } from "@/lib/mcp/catalog";

const page = readFileSync("src/pages/v11/McpControlPlaneV11Page.tsx", "utf8");
const policyHook = readFileSync("src/lib/eva/automation-governance.ts", "utf8");

describe("MCP real-data surfaces", () => {
  it("binds MCP health to authenticated tenant read models", () => {
    expect(page).toContain("useEvaOrchestraReadiness");
    expect(page).toContain("mcpRuntimeEnabled");
    expect(policyHook).toContain("eva_mcp_control_snapshot");
    expect(page).toContain("Atualizar dados reais");
    expect(page).toContain("/mcp");
    expect(EVA_MCP_TOOL_CATALOG).toHaveLength(4);
    expect(EVA_MCP_TOOL_CATALOG.every((tool) => tool.access === "read")).toBe(true);
    expect(EVA_MCP_TOOL_CATALOG.map((tool) => tool.name)).not.toContain("yatta_lab_overview");
    expect(EVA_MCP_TOOL_CATALOG.map((tool) => tool.name)).not.toContain("yatta_lab_task_context");
  });
});
