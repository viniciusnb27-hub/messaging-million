import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8").replace(/\r\n/g, "\n");

describe("conversation lists count messages in the database", () => {
  it.each(["src/pages/LogsPage.tsx", "src/pages/TransfersPage.tsx"])(
    "%s embeds messages(count) instead of downloading message rows",
    (path) => {
      const page = read(path);
      expect(page).toContain("messages(count)");
      expect(page).toContain("message_count: messages?.[0]?.count ?? 0");
      expect(page).not.toMatch(/\.from\("messages"\)\s*\.select\("conversation_id"\)/);
    },
  );
});
