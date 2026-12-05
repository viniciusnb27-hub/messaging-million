import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("one reactive voice reply control", () => {
  it("keeps the C-Level authorization single-use, tenant-bound and fail-closed", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260829000600_voice_one_reactive_reply_control.sql",
    );

    expect(migration).toContain("private.eva_is_c_level_owner(p_actor_user_id)");
    expect(migration).toContain("p_ttl_seconds not between 60 and 900");
    expect(migration).toContain("max_attempts, used_attempts");
    expect(migration).toContain("1, 0, btrim(p_reason)");
    expect(migration).toContain("voice_reactive_reply_receptive_agent_ambiguous");
    expect(migration).toContain("insert into public.agent_devices");
    expect(migration).toContain("voice_reactive_reply_conversation_ambiguous");
    expect(migration).toContain(
      "private.eva_external_effect_allowed_internal('whatsapp_agent_reply', p_empresa_id)",
    );
    expect(migration).toContain("campaign_id = null");
    expect(migration).toContain("blast_contact_id = null");
    expect(migration).toContain(
      "revoke all on function public.eva_voice_authorize_one_reactive_reply_for_actor",
    );
    expect(migration).toContain(
      "grant execute on function public.eva_voice_authorize_one_reactive_reply_for_actor",
    );
  });

  it("does not accept an agent, device, TTL or secret from the browser", async () => {
    const [control, api, page] = await Promise.all([
      readProjectFile("supabase/functions/elevenlabs-voice-control/index.ts"),
      readProjectFile("src/lib/eva/v11/api.ts"),
      readProjectFile("src/components/integrations/IntegrationSettingsPanels.tsx"),
    ]);

    expect(control).toContain('action: z.literal("authorize_one_reactive_reply")');
    expect(control).toContain("p_ttl_seconds: 900");
    expect(control).toContain("resolveVoiceDevice");
    expect(await readProjectFile("supabase/functions/_shared/voice-device.ts")).toContain(
      'ilike("instance_name", "chip06")',
    );
    expect(control).toContain("eva_voice_authorize_one_reactive_reply_for_actor");
    expect(control).not.toContain("reactiveReplySchema.extend");
    expect(api).toContain("useAuthorizeOneReactiveVoiceReply");
    expect(api).toContain('action: "authorize_one_reactive_reply"');
    expect(page).toContain("Liberar 1 resposta de teste");
  });
});
