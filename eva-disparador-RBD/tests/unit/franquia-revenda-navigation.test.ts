import { describe, expect, it } from "vitest";
import { FRANCHISE_WORKSPACE_NAVIGATION } from "@/components/eva/FranchiseWorkspaceShell";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";

describe("unified franchise (revenda) space", () => {
  it("shows the reseller tabs inside /franquia", () => {
    expect(FRANCHISE_WORKSPACE_NAVIGATION.slice(0, 6).map((item) => item.label)).toEqual([
      "Visão geral",
      "Leads",
      "Clientes",
      "Equipe",
      "Vender",
      "Comissão",
    ]);
    for (const item of FRANCHISE_WORKSPACE_NAVIGATION) {
      expect(item.href.startsWith("/franquia")).toBe(true);
    }
  });

  it("keeps every franchise tab behind the own-unit capability", () => {
    const keys = FRANCHISE_WORKSPACE_NAVIGATION.map((item) => item.moduleKey);
    for (const key of keys) {
      const module = EVA_V11_MODULES.find((candidate) => candidate.key === key);
      expect(module?.path).toBeDefined();
      expect(module?.capability).toMatch(/^franchise\..*own\.read$/);
    }
  });

  it("has no separate /revenda space", () => {
    expect(EVA_V11_MODULES.some((module) => module.path.startsWith("/revenda"))).toBe(false);
  });

  it("keeps reseller registration owner-only", () => {
    const module = EVA_V11_MODULES.find((candidate) => candidate.key === "management.revendas");
    expect(module?.path).toBe("/gestao/revendas");
    expect(module?.capability).toBe("org.manage");
    expect(module?.roles).toEqual(["c_level"]);
  });
});
