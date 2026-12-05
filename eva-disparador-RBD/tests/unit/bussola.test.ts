import { readFileSync } from "node:fs";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  bussolaConfirmMissing,
  bussolaErrorMessage,
  bussolaTriageComplete,
} from "@/lib/eva/bussola";
import bussolaReadTool from "@/lib/mcp/tools/bussola-read";

const EMPRESA = "11111111-1111-4111-8111-111111111111";

describe("Bússola: regras na tela", () => {
  it("fato e decisão pedem fonte para confirmar", () => {
    expect(bussolaConfirmMissing({ kind: "fact" }, {})).toEqual(["fonte"]);
    expect(bussolaConfirmMissing({ kind: "decision" }, { source: " " })).toEqual(["fonte"]);
    expect(bussolaConfirmMissing({ kind: "fact" }, { source: "contrato" })).toEqual([]);
  });

  it("pendência pede responsável e prazo para confirmar", () => {
    expect(bussolaConfirmMissing({ kind: "pending" }, {})).toEqual(["responsável", "prazo"]);
    expect(bussolaConfirmMissing({ kind: "pending" }, { owner: "a", dueOn: "2026-12-01" })).toEqual(
      [],
    );
  });

  it("triagem exige as 5 respostas e o motivo", () => {
    const answers = { goal: "a", gate: "b", dependency: "c", cost: "d", whyNow: "e" };
    expect(bussolaTriageComplete("motivo", answers)).toBe(true);
    expect(bussolaTriageComplete("", answers)).toBe(false);
    expect(bussolaTriageComplete("motivo", { ...answers, cost: " " })).toBe(false);
  });

  it("traduz erro do banco sem mostrar o código", () => {
    expect(bussolaErrorMessage(new Error("BUSSOLA-403"))).toBe("Você não tem acesso a esta ação.");
    expect(bussolaErrorMessage(new Error("qualquer"))).not.toContain("qualquer");
  });
});

describe("Bússola: leitura pela IA", () => {
  afterEach(() => vi.restoreAllMocks());

  it("chama só a RPC de leitura, com o token de quem autenticou", async () => {
    vi.stubEnv("SUPABASE_PUBLISHABLE_KEY", "publishable-test");
    const fetchImpl = vi
      .spyOn(globalThis, "fetch")
      .mockImplementation(async () => Response.json({ policies: [], items: [] }));
    const context = { getToken: () => "token-do-usuario" };

    await bussolaReadTool.handler({ empresaId: EMPRESA, kind: "fact" }, context as never);

    const urls = fetchImpl.mock.calls.map(([url]) => String(url));
    expect(urls.some((url) => url.endsWith("/rpc/eva_bussola_ai_read"))).toBe(true);
    expect(urls.some((url) => /eva_bussola_(create|confirm|archive|triage)/.test(url))).toBe(false);
    const headers = fetchImpl.mock.calls.at(-1)?.[1]?.headers as Record<string, string>;
    expect(headers.Authorization).toBe("Bearer token-do-usuario");
  });
});

describe("Bússola: sigilo no bundle", () => {
  it("texto de registro não fica em arquivo que vai para o navegador", () => {
    const client = readFileSync("src/lib/eva/bussola.ts", "utf8");
    expect(client).not.toMatch(/societ|remunera|diagn[oó]stico/i);
  });
});
