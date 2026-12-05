import { describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import path from "node:path";
import { paceSecondsPerMessage } from "../../supabase/functions/_shared/blastDeviceRotation";

vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn() } }));
import {
  describeAgentCapacity,
  minutesToDrain,
  paceSecondsPerMessage as uiPace,
  remainingToday,
  type AgentCapacity,
} from "@/lib/eva/dispatch-capacity-client";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

const agent = (overrides: Partial<AgentCapacity> = {}): AgentCapacity => ({
  agentId: "a1",
  agentName: "Agente 4",
  chipsTotal: 3,
  chipsConnected: 3,
  dailyCapacity: 150,
  usedToday: 30,
  pendingContacts: 200,
  runningCampaigns: 1,
  pausedForChips: 0,
  intervalSeconds: 45,
  ...overrides,
});

describe("dispatch pace", () => {
  it("divides the owner's per-chip interval by the connected chips, never under 5 s", () => {
    expect(paceSecondsPerMessage(45, 1)).toBe(45);
    expect(paceSecondsPerMessage(45, 3)).toBe(15);
    expect(paceSecondsPerMessage(45, 0)).toBe(45);
    expect(paceSecondsPerMessage(6, 10)).toBe(5);
    expect(paceSecondsPerMessage(Number.NaN, 2)).toBe(23);
    expect(uiPace(45, 3)).toBe(paceSecondsPerMessage(45, 3));
  });
});

describe("capacity read model (UI)", () => {
  it("explains what fits today and how long it takes", () => {
    const a = agent();
    expect(remainingToday(a)).toBe(120);
    expect(minutesToDrain(a)).toBe(30);
    expect(describeAgentCapacity(a)).toBe(
      "120 de 200 saem hoje (≈ 30 min); o resto fica para amanhã.",
    );
    expect(describeAgentCapacity(agent({ pendingContacts: 10 }))).toBe(
      "10 na fila saem em ≈ 3 min.",
    );
    expect(describeAgentCapacity(agent({ chipsConnected: 0 }))).toBe(
      "Nenhum chip conectado: nada sai hoje.",
    );
    expect(describeAgentCapacity(agent({ usedToday: 150 }))).toContain(
      "já atingiram o limite de hoje",
    );
    expect(describeAgentCapacity(agent({ pendingContacts: 0 }))).toBe(
      "Sem contatos na fila. Sobram 120 envios hoje.",
    );
    expect(minutesToDrain(agent({ chipsConnected: 0 }))).toBeNull();
  });
});

describe("dispatch capacity source contracts", () => {
  const sql = read("supabase/migrations/20261020000300_eva_dispatch_capacity.sql");
  const processor = read("supabase/functions/blast-processor/index.ts");
  const scheduler = read("scripts/eva-scheduler.mjs");

  it("start_blast_campaign staggers by interval ÷ connected chips and keeps every guard", () => {
    expect(sql).toContain(
      "v_chips := greatest(1, coalesce(private.eva_campaign_connected_chips(p_campaign_id), 0));",
    );
    expect(sql).toContain(
      "v_pace := greatest(5, ceil(greatest(campaign_row.interval_seconds, 5)::numeric / v_chips)::integer);",
    );
    expect(sql).toContain("make_interval(secs => ordered_contacts.position::integer * v_pace)");
    expect(sql).toContain("campaign_row.user_id is distinct from auth.uid()");
    expect(sql).toContain("Resolve unknown deliveries before restarting the campaign");
    expect(sql).toContain("Campaign cancellation is still in progress");
    expect(sql).toContain(
      "grant execute on function public.start_blast_campaign(uuid) to authenticated;",
    );
    expect(sql).toContain("pause_code = null where id = p_campaign_id");
  });

  it("the capacity overview is read-only and gated by integrations.read", () => {
    expect(sql).toContain("'integrations.read'");
    expect(sql).toContain(
      "grant execute on function public.eva_dispatch_capacity_overview(uuid) to authenticated;",
    );
    const overview = sql.slice(sql.indexOf("function public.eva_dispatch_capacity_overview"));
    expect(overview).not.toMatch(/\bupdate public\.|\binsert into public\./);
    expect(sql).toContain("a.type = 'prospecting'");
  });

  it("the processor paces the next contact by connected chips after a send", () => {
    expect(processor).toContain("const connectedChips = eligibleDevices(pool, new Set()).length;");
    // Ritmo dos chips (intervalo ÷ chips, piso configurável) ou o da meta do dia, o mais lento.
    expect(processor).toMatch(
      /campaignPaceSeconds\(\s*intervalSeconds,\s*connectedChips,\s*pace\.minPaceSeconds,\s*pace\.targetPace,/,
    );
    const normalized = processor.replace(/\s+/g, " ");
    expect(
      normalized.match(
        /scheduleNextContact\( ?client, campaign\.id, campaign\.interval_seconds, connectedChips, batch\.pace,? ?\)/g,
      )?.length,
    ).toBe(3);
  });

  it("the scheduler may poll dispatch every 15 s but keeps 60 s as the default", () => {
    expect(scheduler).toContain("const MIN_BLAST_INTERVAL_MS = 15_000;");
    expect(scheduler).toContain("const DEFAULT_BLAST_INTERVAL_MS = 60_000;");
    expect(scheduler.replace(/\s+/g, "")).toContain(
      'readIntervalMs(env,"EVA_BLAST_INTERVAL_MS",DEFAULT_BLAST_INTERVAL_MS,MIN_BLAST_INTERVAL_MS',
    );
    expect(read("deploy/env/scheduler.env.example")).toContain("EVA_BLAST_INTERVAL_MS=60000");
  });
});
