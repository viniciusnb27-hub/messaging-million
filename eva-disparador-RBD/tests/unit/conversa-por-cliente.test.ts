import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  describeMessageChip,
  formatChipPhone,
  threadUsesSeveralChips,
} from "@/lib/inboxPresentation";
import { loadConversationThreadIds } from "../../supabase/functions/_shared/conversation-thread";

const read = (path: string) => readFileSync(path, "utf8").replace(/\r\n/g, "\n");

function fakeSupabase(result: { data: unknown; error: unknown } | Error) {
  const calls: Array<[string, ...unknown[]]> = [];
  const builder: Record<string, (...args: unknown[]) => unknown> = {};
  for (const method of ["select", "eq", "order"]) {
    builder[method] = (...args: unknown[]) => {
      calls.push([method, ...args]);
      return builder;
    };
  }
  builder.limit = (...args: unknown[]) => {
    calls.push(["limit", ...args]);
    if (result instanceof Error) return Promise.reject(result);
    return Promise.resolve(result);
  };
  return {
    calls,
    client: {
      from: (table: string) => {
        calls.push(["from", table]);
        return builder;
      },
    },
  };
}

describe("conversa por cliente: linha do tempo", () => {
  it("junta a raiz com as conversas mescladas nela", async () => {
    const fake = fakeSupabase({ data: [{ id: "old-1" }, { id: "old-2" }], error: null });
    await expect(loadConversationThreadIds(fake.client, "root")).resolves.toEqual([
      "root",
      "old-1",
      "old-2",
    ]);
    expect(fake.calls).toContainEqual(["eq", "merged_into_conversation_id", "root"]);
  });

  it("devolve só a raiz quando a coluna ainda não existe ou a leitura falha", async () => {
    const missing = fakeSupabase({ data: null, error: { code: "42703" } });
    await expect(loadConversationThreadIds(missing.client, "root")).resolves.toEqual(["root"]);
    const broken = fakeSupabase(new Error("network"));
    await expect(loadConversationThreadIds(broken.client, "root")).resolves.toEqual(["root"]);
  });

  it("o agente lê o histórico da linha do tempo inteira", () => {
    const source = read("supabase/functions/process-message/index.ts");
    expect(source).toContain(
      "const threadConversationIds = await loadConversationThreadIds(supabase, job.conversation_id);",
    );
    const historyRead = source.slice(
      source.indexOf('.from("messages")\n            .select("id, role, content, created_at")'),
    );
    expect(historyRead.slice(0, historyRead.indexOf(".limit(50)"))).toContain(
      '.in("conversation_id", threadConversationIds)',
    );
  });

  it("o Inbox esconde as conversas mescladas e lê as mensagens da linha do tempo", () => {
    const source = `${read("src/pages/InboxPage.tsx")}\n${read("src/components/inbox/useConversationMessages.ts")}`;
    expect(source).toContain('.not("merged_into_conversation_id", "is", null)');
    expect(source).toContain('.in("conversation_id", threadIds)');
    expect(source).toContain("source_device_id");
  });
});

describe("conversa por cliente: chip de cada mensagem", () => {
  it("formata o número do chip", () => {
    expect(formatChipPhone("5541999990000")).toBe("(41) 99999-0000");
    expect(formatChipPhone("4133330000")).toBe("(41) 3333-0000");
    expect(formatChipPhone(null)).toBe("");
  });

  it("descreve o chip pelo nome e número", () => {
    expect(describeMessageChip({ id: "a", name: "Chip 01", phone_number: "5541999990000" })).toBe(
      "Chip 01 · (41) 99999-0000",
    );
    expect(describeMessageChip({ id: "a", name: "Chip 01", phone_number: null })).toBe("Chip 01");
    expect(describeMessageChip(null)).toBe("Chip não identificado");
  });

  it("só marca o chip quando a conversa passou por mais de um", () => {
    expect(threadUsesSeveralChips([{ source_device_id: "a" }, { source_device_id: "a" }])).toBe(
      false,
    );
    expect(threadUsesSeveralChips([{ source_device_id: "a" }, { source_device_id: "b" }])).toBe(
      true,
    );
    expect(threadUsesSeveralChips([{ source_device_id: null }])).toBe(false);
  });
});
