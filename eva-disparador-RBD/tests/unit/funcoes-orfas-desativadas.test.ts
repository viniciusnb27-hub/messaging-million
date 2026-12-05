import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";

// Decisão do dono de 26/10, item 7: as funções órfãs viram 410 "Função desativada", sem apagar.
const ORFAS = [
  "tenant-users",
  "salvy-provision-number",
  "uazapi-live-status",
  "evolution-live-status",
  "bridge-sync-user",
  "eva-voice-library-test-dispatch",
  // 14/11/2026 (auditoria A5, plano V2 item V8): só existiam em produção, sem código nem chamador.
  "academy-sso",
  "clinic-sso",
  "dev-portal-authorize",
  "asaas-gateway",
  "cofre-workspace",
  "cofre-overview",
  "cofre-segments",
  "cofre-settings",
  "cofre-campaign-state",
  "mobi-outbound-readiness",
  "salvy-area-codes",
  "salvy-link-whatsapp-instance",
  "chip-warmup-command",
  // 16/11/2026: runtime do Éden aposentado (parado em produção desde 01/09 e 26/10).
  "eden-runtime",
  "eden-sync",
  "eden-embedding-worker",
] as const;

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

afterEach(() => {
  vi.unstubAllGlobals();
  vi.resetModules();
});

describe("funções órfãs desativadas", () => {
  it.each(ORFAS)("%s responde 410 Função desativada, sem efeito", async (name) => {
    let handler: ((request: Request) => Response | Promise<Response>) | undefined;
    vi.stubGlobal("Deno", {
      serve: (fn: typeof handler) => {
        handler = fn;
      },
    });
    await import(`../../supabase/functions/${name}/index.ts`);
    expect(handler).toBeTypeOf("function");
    for (const method of ["POST", "GET", "OPTIONS"]) {
      const response = await handler!(
        new Request(`https://example.test/functions/v1/${name}`, { method }),
      );
      expect(response.status).toBe(410);
      expect(response.headers.get("cache-control")).toBe("no-store");
      expect(await response.json()).toEqual({
        error: { code: "function_disabled", message: "Função desativada." },
      });
    }
    const source = read(`supabase/functions/${name}/index.ts`);
    expect(source).not.toMatch(/Deno\.env|createClient|fetch\(|import /);
  });

  // dev-portal-authorize rodava sem JWT em produção; a lápide passa a exigir JWT, como as outras.
  it("config.toml exige JWT em todas as lápides", () => {
    const config = read("supabase/config.toml");
    for (const name of ORFAS) {
      expect(config).toContain(`[functions.${name}]\nverify_jwt = true`);
      expect(config.split(`[functions.${name}]`).length).toBe(2);
    }
  });
});
