import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(path, "utf8").replace(/\r\n/g, "\n");

describe("agent reply context uses the latest messages", () => {
  it("process-message reads the newest 50 and restores chronological order", () => {
    const source = read("supabase/functions/process-message/index.ts");
    const historyRead = source.slice(
      source.indexOf('.from("messages")\n            .select("id, role, content, created_at")'),
    );
    const query = historyRead.slice(0, historyRead.indexOf(".limit(50)"));
    expect(query).toContain('.order("created_at", { ascending: false })');
    expect(query).not.toContain("ascending: true");
    expect(source).toContain("history = [...(historyResult.data ?? [])].reverse();");
  });

  it("process-message-worker counts the same newest 50", () => {
    const source = read("supabase/functions/process-message-worker/index.ts");
    const historyRead = source.slice(
      source.indexOf("const { data: history, error: historyError }"),
    );
    expect(historyRead.slice(0, historyRead.indexOf(".limit(50)"))).toContain(
      '.order("created_at", { ascending: false })',
    );
  });
});
