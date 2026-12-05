import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("governed conversation control", () => {
  it("rejects direct browser state writes and requires governed commands", () => {
    const inbox = readProjectFile("src/components/inbox/useConversationControl.ts");
    const conversationTab = readProjectFile("src/components/crm/lead-tabs/ConversationTab.tsx");

    for (const source of [inbox, conversationTab]) {
      expect(source).toContain('rpc("eva_conversation_takeover"');
      expect(source).toContain('rpc("eva_conversation_return_to_ai"');
      expect(source).not.toMatch(/\.update\(\{\s*agent_paused:/);
    }
  });

  it("makes return-to-EVA evidence, current ownership, receipts, and the composer guard mandatory", () => {
    const migration = readProjectFile(
      "supabase/migrations/20260901025815_eva_conversation_control_authority.sql",
    );
    const sendMessage = readProjectFile("supabase/functions/send-message/index.ts");

    expect(migration).toContain("eva_guard_conversation_control_write");
    expect(migration).toContain("Only the current human owner can return this conversation to EVA");
    expect(migration).toContain("Return-to-AI evidence and idempotency key are required");
    expect(migration).toContain("eva_conversation_control_receipts");
    expect(migration).toMatch(
      /eva_conversation_return_to_ai[\s\S]*?declare[\s\S]*?v_human_owner_id uuid;[\s\S]*?begin/,
    );
    expect(sendMessage).toMatch(/rpc\(\s*"eva_conversation_human_send_allowed"/);
  });

  it("gives every manual lead-tab send an idempotency key required by the provider boundary", () => {
    const conversationTab = readProjectFile("src/components/crm/lead-tabs/ConversationTab.tsx");

    expect(conversationTab).toMatch(
      /functions\.invoke\("send-message",\s*\{\s*body:\s*\{[\s\S]*?idempotency_key:\s*crypto\.randomUUID\(\)/,
    );
  });
});
