import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const workflowPath = ".github/workflows/activate-eva-native-voice-canary.yml";

describe("EVA native voice production activation", () => {
  it("uses the single EVA platform integration and a bounded canary scope", async () => {
    const workflow = await readFile(resolve(process.cwd(), workflowPath), "utf8");

    expect(workflow).toContain("ENABLE_EVA_NATIVE_VOICE_CANARY");
    expect(workflow).toContain('test "$GITHUB_REF" = "refs/heads/main"');
    expect(workflow).toContain('test "$GITHUB_SHA" = "$main_sha"');
    expect(workflow).toContain("x-eva-release:");
    expect(workflow).toContain('index("ELEVENLABS_API_KEY")');
    expect(workflow).toContain("notify pgrst, 'reload schema';");
    expect(workflow).toContain("/database/query");
    expect(workflow).toContain("read_only:false");
    expect(workflow).toContain("ELEVENLABS_ZERO_RETENTION_MODE=true");
    expect(workflow).toContain("eva_voice_reply_configure");
    expect(workflow).toContain("eva_voice_reply_resolve");
    expect(workflow).toContain("EVA_RPC_STAGE=");
    expect(workflow).toContain("EVA_RPC_FAILED rpc=%s http=%s attempts=6");
    expect(workflow).toContain("for attempt in 1 2 3 4 5 6");
    expect(workflow).toContain('if [ "$http_code" != "404" ]');
    expect(workflow).toContain("EVA_REST_FAILED stage=%s http=%s");
    expect(workflow).toContain("eva_admin_feature_flag_status");
    expect(workflow).not.toContain("eva_admin_set_feature_flag");
    expect(workflow).toContain(".config.allowed_user_ids // []");
    expect(workflow).toContain(".config.allowed_position_keys // []");
    expect(workflow).toContain(".config.allowed_business_unit_ids // []");
    expect(workflow).toContain(
      "rpc eva_voice_transcription_arm_next_inbound_conversation_for_actor",
    );
    expect(workflow).toContain("63-character endpoint");
    expect(workflow).not.toContain(
      "rpc eva_voice_transcription_arm_next_inbound_conversation_for_actor_by_phone",
    );
    expect(workflow).toContain("eva_voice_authorize_one_reactive_reply_for_actor");
    expect(workflow).not.toContain("rpc eva_external_effect_allowed");
    expect(workflow).toContain("mobimedical-67043320000108");
    expect(workflow).toContain("instance_name=ilike.chip06");
    expect(workflow).toContain("p_ttl_seconds:900");
    expect(workflow).toContain("rollback_voice_reply");
    expect(workflow).toContain("previous_reply");
    expect(workflow).toContain("transcription_policy_changed:false");
    expect(workflow).toContain("voice_reply_policy_persistent:true");
    expect(workflow).toContain("campaigns_changed:false");
  });

  it("never accepts or prints the ElevenLabs credential", async () => {
    const workflow = await readFile(resolve(process.cwd(), workflowPath), "utf8");

    expect(workflow).not.toMatch(/^\s+elevenlabs_api_key:/im);
    expect(workflow).not.toMatch(/echo[^\n]*ELEVENLABS_API_KEY/i);
    expect(workflow).not.toContain("api.elevenlabs.io");
  });
});
