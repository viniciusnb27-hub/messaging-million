import { describe, expect, it } from "vitest";
import { isVenderModeActive } from "@/lib/eva/v11/module-access";
import type { EvaV11RuntimeContext } from "@/lib/eva/v11/runtime";

const ctx = (roles: string[], flags: Record<string, boolean>, ownerCLevel = false) =>
  ({
    roles,
    featureFlags: flags,
    capabilities: ["*"],
    ownerCLevel,
  }) as unknown as EvaV11RuntimeContext;

describe("isVenderModeActive", () => {
  it("fica desligado sem runtime ou com a flag desligada/ausente", () => {
    expect(isVenderModeActive(null)).toBe(false);
    expect(isVenderModeActive(ctx(["seller"], {}))).toBe(false);
    expect(isVenderModeActive(ctx(["seller"], { "eva.vender_v1": false }))).toBe(false);
  });
  it("liga só para o vendedor com a flag ligada", () => {
    expect(isVenderModeActive(ctx(["seller"], { "eva.vender_v1": true }))).toBe(true);
  });
  it("não leva Diretoria, admin nem outros papéis", () => {
    const on = { "eva.vender_v1": true };
    expect(isVenderModeActive(ctx(["c_level"], on, true))).toBe(false);
    expect(isVenderModeActive(ctx(["admin"], on))).toBe(false);
    expect(isVenderModeActive(ctx(["seller", "c_level"], on))).toBe(false);
    expect(isVenderModeActive(ctx(["supervisor"], on))).toBe(false);
    expect(isVenderModeActive(ctx(["seller", "admin"], on, false), "seller")).toBe(false);
  });
  it("segue o contexto Atuar como: supervisor não ativa o modo vendedor", () => {
    const on = { "eva.vender_v1": true };
    const dual = ctx(["seller", "supervisor", "franchise_manager"], on);
    expect(isVenderModeActive(dual, "seller")).toBe(true);
    expect(isVenderModeActive(dual, "supervisor")).toBe(false);
    // Sem contexto informado, só quem tem apenas o papel de vendedor.
    expect(isVenderModeActive(dual)).toBe(false);
    expect(isVenderModeActive(dual, null)).toBe(false);
    expect(isVenderModeActive(ctx(["seller"], on), null)).toBe(true);
    expect(isVenderModeActive(ctx(["seller"], on), "supervisor")).toBe(false);
  });
});
