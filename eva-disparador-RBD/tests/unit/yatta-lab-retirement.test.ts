import { existsSync, readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { EVA_MCP_TOOL_CATALOG } from "@/lib/mcp/catalog";

const read = (path: string) => readFileSync(path, "utf8");

describe("Yatta Lab retirement from EVA runtime", () => {
  it("removes the route, executive card, runtime and MCP tools", () => {
    expect(read("src/App.tsx")).not.toContain('path="/lab/');
    expect(read("src/lib/eva/v11/planned-routes.tsx")).not.toContain("EvolutionLabV11Page");
    expect(read("src/pages/v11/CLevelSpacesPage.tsx")).not.toContain('title: "Yatta Lab"');
    expect(EVA_MCP_TOOL_CATALOG.map((tool) => tool.name)).not.toContain("yatta_lab_overview");
    expect(EVA_MCP_TOOL_CATALOG.map((tool) => tool.name)).not.toContain("yatta_lab_task_context");
    expect(read("src/lib/mcp/index.ts")).not.toContain("yattaLab");
    expect(read("src/lib/llm-gateway/mcp-read-contract.ts")).not.toContain("yatta_lab_");
    expect(existsSync("src/pages/v11/EvolutionLabV11Page.tsx")).toBe(false);
    expect(existsSync("src/lib/eva/yatta-lab/mcp-context.ts")).toBe(false);
    expect(existsSync("src/lib/mcp/tools/yatta-lab-overview.ts")).toBe(false);
    expect(existsSync("src/lib/mcp/tools/yatta-lab-task-context.ts")).toBe(false);
  });

  it("removes the developer tooling, scripts and agent instructions", () => {
    expect(existsSync("scripts/yatta-lab")).toBe(false);
    expect(existsSync(".agents/skills")).toBe(false);
    expect(existsSync("vitest.yatta-tools.config.ts")).toBe(false);
    expect(read("package.json")).not.toMatch(/yatta-lab|yatta-tools/);
    expect(read("vitest.config.ts")).not.toContain("yatta");
    expect(read("AGENTS.md")).not.toMatch(/yatta-lab|Yatta Lab/i);
    expect(read(".github/workflows/ci.yml")).not.toContain("yatta");
  });
});
