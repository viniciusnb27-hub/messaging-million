import { readFile, readdir } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const root = resolve(process.cwd());

describe("inbound provider-id device isolation", () => {
  it("uses device and user role before adopting or reusing inbound messages", async () => {
    const source = await readFile(resolve(root, "supabase/functions/_shared/inbound.ts"), "utf8");
    expect(source).toContain('.eq("source_device_id", deviceId)');
    expect(source).toContain('.eq("role", "user")');
    expect(source).toContain("conversationMatchesInboundScope");
    expect(source).toContain("Inbound duplicate does not match the current device and contact.");
    expect(source).toContain('reason: "inbound_scope_mismatch"');
  });

  it("recovers a webhook only for the matching device, inbound role, and phone", async () => {
    const source = await readFile(
      resolve(root, "supabase/functions/check-webhook/index.ts"),
      "utf8",
    );
    expect(source).toContain("deviceId: string");
    expect(source).toContain('.eq("source_device_id", deviceId)');
    expect(source).toContain('.eq("role", "user")');
    expect(source).toContain('canonicalPhone(conversation.contact_number ?? "") === contactNumber');
  });

  it("has exactly one forward migration that derives source device and replaces global uniqueness", async () => {
    const names = await readdir(resolve(root, "supabase/migrations"));
    const matches = names.filter((name) => name.endsWith("_eva_inbound_device_preproduction.sql"));
    expect(matches).toHaveLength(1);
    const migration = await readFile(resolve(root, "supabase/migrations", matches[0]), "utf8");
    expect(migration).toContain(
      "source_device_id uuid references public.devices(id) on delete set null",
    );
    expect(migration).toContain("eva_sync_message_source_device");
    expect(migration).toContain("eva_sync_conversation_message_source_device");
    expect(migration).toContain("for share");
    expect(migration).toContain("drop index if exists public.idx_messages_evolution_id");
    expect(migration).toContain("(source_device_id, role, evolution_message_id)");
  });
});
