import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8");

describe("Inbox lists only the selected company", () => {
  const inbox = read("src/pages/InboxPage.tsx");

  it("filters every conversations read and the realtime channel by empresa_id", () => {
    expect(inbox).toContain("getSelectedEmpresaId(user?.id)");
    // Main list, replied-badge read, latest-job read, merged-conversation read and the
    // deep-link read.
    expect(inbox.match(/\.filter\("empresa_id", "eq", empresaId\)/g)?.length).toBe(5);
    expect(inbox).toContain("filter: `empresa_id=eq.${empresaId}`");
  });

  it("bounds the list and reads the decorations for the same most recent page", () => {
    expect(inbox).toContain("const INBOX_LIST_LIMIT = 500;");
    expect(inbox.match(/\.limit\(INBOX_LIST_LIMIT\)/g)?.length).toBe(4);
    expect(inbox.match(/\.order\("last_message_at", \{ ascending: false \}\)/g)?.length).toBe(4);
    expect(inbox).toContain("INBOX_REFRESH_DEBOUNCE_MS");
  });

  it("asks for a company instead of listing every company when none is selected", () => {
    expect(inbox).toContain("Selecione uma empresa para ver as conversas.");
  });

  it("transfers page is scoped the same way", () => {
    const transfers = read("src/pages/TransfersPage.tsx");
    expect(transfers).toMatch(/\.filter\(\s*"empresa_id",\s*"eq",/);
  });
});
