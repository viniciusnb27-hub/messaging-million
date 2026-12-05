import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260915043241_eva_receptive_text_continuous_activation.sql";

describe("receptive text continuous activation contract", () => {
  it("adds a human-approved, text-only command without changing campaigns or voice", async () => {
    const source = await readFile(migrationPath, "utf8");

    expect(source).toContain("whatsapp.receptive_text.continuous.activate");
    expect(source).toContain("RECEPTIVE_TEXT_CONTINUOUS_ACTIVATION");
    expect(source).toContain("voiceChanged', false");
    expect(source).toContain("campaignsChanged', false");
    expect(source).toContain("receptive_text_activation_c_level_required");
    expect(source).toContain("receptive_text_activation_reply_effect_disabled");
    expect(source).toContain("scope_policy = 'fresh_inbound_continuous'");
    expect(source).not.toContain("eva_voice_reply_configure(");
  });

  it("requires a new canonical inbound message for every continuous reply", async () => {
    const [migration, delivery, processor] = await Promise.all([
      readFile(migrationPath, "utf8"),
      readFile("supabase/functions/_shared/messageDelivery.ts", "utf8"),
      readFile("supabase/functions/process-message/index.ts", "utf8"),
    ]);

    expect(migration).toContain("add column if not exists inbound_message_id uuid");
    expect(migration).toContain("on delete restrict");
    expect(migration).toContain("eva_receptive_text_continuous_delivery_required");
    expect(migration).toContain("p_incoming_message_id uuid");
    expect(migration).toContain("inbound_message.role = 'user'");
    expect(migration).toContain("inbound_message.source_device_id = p_device_id");
    expect(migration).toContain("inbound_message.created_at >= scope.starts_at");
    expect(migration).toContain(
      "reservation.inbound_message_id is not distinct from p_incoming_message_id",
    );
    expect(migration).toContain("scope.scope_policy = 'bounded'");
    expect(migration).toContain("conversation.campaign_id is null");
    expect(delivery).toContain("incomingMessageId?: string | null");
    expect(delivery).toContain("p_incoming_message_id: context.incomingMessageId ?? null");
    expect(delivery).toContain('scopeError?.code === "PGRST202"');
    expect(processor).toContain("incomingMessageId = job.incoming_message_id ?? null");
    expect(processor).toContain("forceTextOnlyReceptiveReply");
    expect(processor).toContain(
      "Skipping media processing: transfer in progress or text-only reactive scope",
    );
  });
});
