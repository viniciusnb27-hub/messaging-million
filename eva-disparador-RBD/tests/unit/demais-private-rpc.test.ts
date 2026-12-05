import fs from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

// elevenlabs-voice-control, eva-public-data, eva-public-data-config and
// product-sso-handoff reach the private schema only through public,
// service-role-only RPCs (PostgREST answers 406 PGRST106 to .schema("private")).
const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");
const migration = "supabase/migrations/20261020230200_eva_demais_private_rpc.sql";

describe("remaining Edge Functions use service-role RPCs", () => {
  it.each([
    [
      "elevenlabs-voice-control",
      [
        'service.rpc("eva_voice_egress_prepare_for_actor"',
        'service.rpc("eva_voice_egress_arm_for_actor"',
        'service.rpc("eva_voice_egress_revoke_for_actor"',
      ],
    ],
    [
      "eva-public-data",
      ['db.rpc("eva_public_data_record_provenance"', 'db.rpc("eva_public_data_store_cache"'],
    ],
    [
      "eva-public-data-config",
      ['"eva_public_data_provider_config_read"', '"eva_public_data_provider_config_save"'],
    ],
    ["product-sso-handoff", ["const broker = createServiceClient();"]],
    ["asaas-nominal-pix", ['service.rpc("eva_service_is_c_level_owner"']],
    [
      "eva-voice-library-render",
      [
        'service.rpc("eva_service_is_c_level_owner"',
        '"eva_voice_library_pending_items"',
        '"eva_voice_library_record_render"',
      ],
    ],
  ])("%s does not call the private schema", (name, calls) => {
    const source = read(`supabase/functions/${name}/index.ts`);
    expect(source).not.toMatch(/\.schema\(/);
    for (const call of calls) expect(source).toContain(call);
  });

  it("keeps the voice control arguments and error mapping", () => {
    const source = read("supabase/functions/elevenlabs-voice-control/index.ts");
    for (const arg of [
      "p_actor_user_id: actor.id",
      "p_synthetic_audio_sha256: input.synthetic_audio_sha256",
      "p_preflight_sha: input.preflight_sha",
      "p_authorization_id: input.authorization_id",
    ])
      expect(source).toContain(arg);
    expect(source.match(/throw controlError\(error\)/g)?.length).toBeGreaterThanOrEqual(3);
  });

  it("keeps the owner gate and voice-library codes", () => {
    for (const name of ["asaas-nominal-pix", "eva-voice-library-render"])
      expect(read(`supabase/functions/${name}/index.ts`)).toContain('"eva_c_level_owner_required"');
    const render = read("supabase/functions/eva-voice-library-render/index.ts");
    expect(render).toContain('"voice_library_unavailable"');
    expect(render).toContain('"voice_library_persistence_failed"');
    expect(render).toContain('p_failure_code: "storage_upload_failed"');
    expect(read(migration)).toContain("coalesce(private.eva_is_c_level_owner(p_user_id), false)");
  });

  it("keeps the public-data error codes", () => {
    const gateway = read("supabase/functions/eva-public-data/index.ts");
    expect(gateway).toContain('"evidence_registry_unavailable"');
    expect(gateway).toContain('"normalized_cache_unavailable"');
    const config = read("supabase/functions/eva-public-data-config/index.ts");
    expect(config).toContain('"integration_config_unavailable"');
    expect(config).toContain('"integration_config_update_failed"');
    expect(config).toContain("p_config: { ...defaults, ...(input.config ?? {}) }");
  });

  it("issues the Cardápio handoff through the existing public product-control wrapper", () => {
    const core = read("supabase/functions/product-sso-handoff/core.ts");
    expect(core).toContain('broker.rpc("eva_product_control_handoff_issue"');
    expect(core).toContain("p_product_code: CARDAPIO_PRODUCT_CODE");
    const migrations = fs
      .readdirSync(path.join(root, "supabase/migrations"))
      .map((file) => read(`supabase/migrations/${file}`))
      .join("\n");
    expect(migrations).toContain(
      "grant execute on function public.eva_product_control_handoff_issue(text, uuid, uuid, text, integer) to service_role;",
    );
  });

  it("migration keeps every RPC definer-only for service_role and delegates voice checks", () => {
    const sql = read(migration);
    const functions = [
      "eva_voice_egress_prepare_for_actor(uuid, uuid, uuid, text, text, integer, text)",
      "eva_voice_egress_arm_for_actor(uuid, uuid, text, text)",
      "eva_voice_egress_revoke_for_actor(uuid, uuid, text)",
      "eva_public_data_record_provenance(jsonb)",
      "eva_public_data_store_cache(jsonb)",
      "eva_public_data_provider_config_read(uuid)",
      "eva_public_data_provider_config_save(uuid, jsonb, uuid)",
      "eva_service_is_c_level_owner(uuid)",
      "eva_voice_library_pending_items(uuid)",
      "eva_voice_library_record_render(uuid, text, text, text, text, text, text, integer, uuid)",
    ];
    for (const fn of functions) {
      expect(sql).toContain(
        `revoke all on function public.${fn} from public, anon, authenticated;`,
      );
      expect(sql).toContain(`grant execute on function public.${fn} to service_role;`);
    }
    expect(sql.match(/security definer/g)).toHaveLength(functions.length);
    expect(sql.match(/set search_path = ''/g)).toHaveLength(functions.length);
    expect(sql).not.toMatch(/grant [^;]* to (anon|authenticated)/);
    for (const op of ["prepare", "arm", "revoke"])
      expect(sql).toContain(`select private.eva_voice_transcription_egress_${op}_for_actor(`);
  });
});
