import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const source = readFileSync("src/components/AppLayout.tsx", "utf8");

describe("C-Level global function search", () => {
  it("keeps the top action capability-scoped and navigation-only", () => {
    expect(source).toContain('aria-label="Procurar função"');
    expect(source).toContain("searchCLevelFunctions");
    expect(source).toContain("runtime.data?.capabilities");
    expect(source).toContain("navigate(result.href)");
    expect(source).toContain("sem executar nada automaticamente");
  });
});
