import { describe, expect, it } from "vitest";
import {
  formatConversationTimestamp,
  formatMessageTime,
  groupMessagesByDay,
} from "@/lib/inboxPresentation";

const now = new Date("2026-07-12T15:00:00-03:00");

describe("Inbox presentation helpers", () => {
  it("labels recent conversations with a useful calendar reference", () => {
    expect(formatConversationTimestamp("2026-07-12T14:05:00-03:00", now)).toBe("14:05");
    expect(formatConversationTimestamp("2026-07-11T14:05:00-03:00", now)).toBe("Ontem");
    expect(formatConversationTimestamp("2026-07-01T14:05:00-03:00", now)).toBe("01/07");
  });

  it("groups consecutive messages by their calendar day", () => {
    const groups = groupMessagesByDay(
      [
        { id: "1", created_at: "2026-07-11T18:05:00-03:00" },
        { id: "2", created_at: "2026-07-12T09:15:00-03:00" },
        { id: "3", created_at: "2026-07-12T09:20:00-03:00" },
      ],
      now,
    );

    expect(groups).toHaveLength(2);
    expect(groups[0]).toMatchObject({ label: "Ontem", messages: [{ id: "1" }] });
    expect(groups[1]).toMatchObject({ label: "Hoje", messages: [{ id: "2" }, { id: "3" }] });
  });

  it("formats the message time and degrades safely when the date is invalid", () => {
    expect(formatMessageTime("2026-07-12T09:05:00-03:00")).toBe("09:05");
    expect(formatMessageTime("not-a-date")).toBe("");
    expect(formatConversationTimestamp(null, now)).toBe("");
  });
});
