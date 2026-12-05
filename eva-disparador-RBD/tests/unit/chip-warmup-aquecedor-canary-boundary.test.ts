import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

const sourcePath = "supabase/functions/chip-warmup-aquecedor-canary/index.ts";

describe("Aquecedor one-shot external canary boundary", () => {
  it("claims the exact canary through the external-effect lock before resolving credentials or calling upstream", async () => {
    const source = await readFile(sourcePath, "utf8");

    expect(source).toContain('Deno.env.get("AQUECEDOR_CANARY_ENABLED") !== "true"');
    expect(source).toContain('requiredEnv("AQUECEDOR_CANARY_KEY")');
    expect(source).toContain('requiredEnv("AQUECEDOR_CANARY_WARMUP_ID")');
    expect(source).toContain('requiredEnv("AQUECEDOR_CANARY_EMPRESA_ID")');
    expect(source).toContain('requiredEnv("AQUECEDOR_CANARY_INSTANCE_NAME")');
    expect(source).toContain("await requireUser(request)");
    expect(source).toContain('requireEmpresaCapability(request, empresaId, "integrations.read")');
    expect(source).toContain('"eva_my_runtime_context"');
    expect(source).toContain('"canary_forbidden"');
    expect(source).toContain("eva_external_effect_begin");
    expect(source).toContain("p_effect_type: EFFECT_TYPE");
    expect(source).toContain('p_status: "confirmed"');
    expect(source).toContain('p_status: "unknown"');
    expect(source).toContain("canary_already_claimed");
    expect(source).toContain("resolveWarmupForRaul(service");
    expect(source).toContain('warmup.provider !== "uazapi"');
    expect(source).toContain("provisionRaulInstance({");
    expect(source).toContain('event_type: "chip.warmup.aquecedor.canary.executed"');
    expect(source).toContain('event_type: "chip.warmup.aquecedor.canary.unknown"');
    expect(source).toContain("actor_user_id: actorUserId");
    expect(source).toContain("if (finishResult.error || ledgerResult.error)");
    expect(source).toContain('"canary_audit_unavailable"');
    expect(source).not.toContain("removeRaulInstance");
    expect(source).not.toContain("readValidatedJson");
    expect(source).not.toContain("console.");
  });

  it("keeps the provider credential boundary server-side", async () => {
    const client = await readFile("supabase/functions/_shared/raulMaturador.ts", "utf8");

    expect(client).toContain('readEnv("AUTOMIND_BASIC_AUTH")');
    expect(client).toContain("Authorization: authorization");
    expect(client).toContain('"UAZAPI_URL"');
    expect(client).not.toContain("console.");
  });
});
