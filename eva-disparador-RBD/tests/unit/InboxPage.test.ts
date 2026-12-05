import { describe, expect, it } from "vitest";
import { dedupeInboxConversations } from "@/pages/InboxPage";

type ConversationFixture = Parameters<typeof dedupeInboxConversations>[0][number];

function conversationFixture(overrides: Partial<ConversationFixture>): ConversationFixture {
  return {
    id: "conversation-1",
    agent_id: "agent-1",
    device_id: "device-1",
    contact_number: "5511999999999@s.whatsapp.net",
    contact_name: "Contato",
    status: "active",
    agent_paused: false,
    last_message_at: "2026-07-13T10:00:00.000Z",
    agents: null,
    devices: null,
    ...overrides,
  };
}

describe("dedupeInboxConversations", () => {
  it("keeps only the newest conversation for the same phone/device/agent identity", () => {
    const conversations = [
      conversationFixture({
        id: "older",
        last_message_at: "2026-07-13T09:00:00.000Z",
      }),
      conversationFixture({
        id: "newer",
        last_message_at: "2026-07-13T11:00:00.000Z",
      }),
      conversationFixture({
        id: "other-device",
        device_id: "device-2",
        last_message_at: "2026-07-13T08:30:00.000Z",
      }),
      conversationFixture({
        id: "other-agent",
        agent_id: "agent-2",
        last_message_at: "2026-07-13T08:00:00.000Z",
      }),
    ];

    expect(dedupeInboxConversations(conversations).map((conversation) => conversation.id)).toEqual([
      "newer",
      "other-device",
      "other-agent",
    ]);
  });

  it("falls back to conversation id when agent or device identity is incomplete", () => {
    const conversations = [
      conversationFixture({
        id: "missing-device-1",
        device_id: null,
        last_message_at: "2026-07-13T09:00:00.000Z",
      }),
      conversationFixture({
        id: "missing-device-2",
        device_id: null,
        last_message_at: "2026-07-13T11:00:00.000Z",
      }),
      conversationFixture({
        id: "missing-agent-1",
        agent_id: "",
        last_message_at: "2026-07-13T08:00:00.000Z",
      }),
      conversationFixture({
        id: "missing-agent-2",
        agent_id: "",
        last_message_at: "2026-07-13T07:00:00.000Z",
      }),
    ];

    expect(dedupeInboxConversations(conversations).map((conversation) => conversation.id)).toEqual([
      "missing-device-2",
      "missing-device-1",
      "missing-agent-1",
      "missing-agent-2",
    ]);
  });
});
