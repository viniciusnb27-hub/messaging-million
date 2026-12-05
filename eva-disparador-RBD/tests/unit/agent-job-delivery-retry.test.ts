import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import vm from "node:vm";
import ts from "typescript";
import { beforeAll, describe, expect, it } from "vitest";

type Row = {
  id: string;
  conversation_id: string | null;
  content: string | null;
  media_url: string | null;
  media_type: string | null;
  status: string;
  provider_category: string | null;
  idempotency_key: string;
};
type Recover = (
  service: unknown,
  jobId: string,
) => Promise<{ terminal: boolean; recovered: number; retryGeneration: number }>;
type Key = (jobId: string, generation: number, sequence: number) => string;

let recoverAgentJobDeliveries: Recover;
let agentJobDeliveryKey: Key;

beforeAll(async () => {
  const file = await readFile(
    resolve(process.cwd(), "supabase/functions/_shared/messageDelivery.ts"),
    "utf8",
  );
  const start = file.indexOf("// A provider rate limit (429)");
  const end = file.indexOf("export async function deliverTextMessage");
  if (start < 0 || end < start) throw new Error("recovery helper boundary not found");
  const body = file.slice(start, end).replaceAll("export ", "");
  const output = ts.transpileModule(
    `${body}\nglobalThis.__recover = recoverAgentJobDeliveries; globalThis.__key = agentJobDeliveryKey;`,
    { compilerOptions: { module: ts.ModuleKind.None, target: ts.ScriptTarget.ES2022 } },
  ).outputText;
  const context = { globalThis: {} as Record<string, unknown> };
  vm.runInNewContext(output, context);
  recoverAgentJobDeliveries = context.globalThis.__recover as Recover;
  agentJobDeliveryKey = context.globalThis.__key as Key;
});

function service(rows: Row[]) {
  const inserted: unknown[] = [];
  return {
    inserted,
    from(table: string) {
      if (table === "messages") {
        return {
          insert: async (value: unknown) => {
            inserted.push(value);
            return { error: null };
          },
        };
      }
      return { select: () => ({ like: async () => ({ data: rows, error: null }) }) };
    },
  };
}

const row = (status: string, provider_category: string | null, key: string): Row => ({
  id: key,
  conversation_id: "conversation-1",
  content: "Olá",
  media_url: null,
  media_type: null,
  status,
  provider_category,
  idempotency_key: key,
});

describe("agent job delivery retry after a provider rate limit", () => {
  it("does not close the job when the only previous send was rejected with 429", async () => {
    const result = await recoverAgentJobDeliveries(
      service([row("failed", "rate_limit", "agent:job-1:0")]),
      "job-1",
    );
    expect(result).toEqual({ terminal: false, recovered: 0, retryGeneration: 1 });
  });

  it("uses fresh keys on each retry so the closed outbox row is not reused", () => {
    expect(agentJobDeliveryKey("job-1", 0, 0)).toBe("agent:job-1:0");
    expect(agentJobDeliveryKey("job-1", 1, 0)).toBe("agent:job-1:r1:0");
    expect(agentJobDeliveryKey("job-1", 2, 1)).toBe("agent:job-1:r2:1");
  });

  it("counts every 429 attempt so a second retry gets another generation", async () => {
    const result = await recoverAgentJobDeliveries(
      service([
        row("failed", "rate_limit", "agent:job-1:0"),
        row("failed", "rate_limit", "agent:job-1:r1:0"),
      ]),
      "job-1",
    );
    expect(result.terminal).toBe(false);
    expect(result.retryGeneration).toBe(2);
  });

  it("closes the job when a previous attempt may have reached the contact", async () => {
    for (const status of ["accepted", "sending", "delivery_unknown"]) {
      const fake = service([
        row("failed", "rate_limit", "agent:job-1:0"),
        row(status, null, "agent:job-1:r1:0"),
      ]);
      const result = await recoverAgentJobDeliveries(fake, "job-1");
      expect(result.terminal).toBe(true);
    }
  });

  it("keeps non-retryable rejections terminal", async () => {
    for (const category of ["validation", "auth", "disconnected", null]) {
      const result = await recoverAgentJobDeliveries(
        service([row("failed", category, "agent:job-1:0")]),
        "job-1",
      );
      expect(result.terminal).toBe(true);
    }
  });

  it("re-persists accepted replies in the conversation", async () => {
    const fake = service([row("accepted", null, "agent:job-1:0")]);
    const result = await recoverAgentJobDeliveries(fake, "job-1");
    expect(result.recovered).toBe(1);
    expect(fake.inserted).toHaveLength(1);
  });
});
