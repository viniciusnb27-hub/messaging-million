import { describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import path from "node:path";

vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn() } }));
import {
  blockingChecks,
  canLaunch,
  checkActionHref,
  describePace,
  estimateFinish,
  explainLaunchError,
  formatDuration,
  formatFinish,
  launchSummary,
  renderMessagePreview,
  replyScopeLabel,
  summarizeLive,
  type CampaignLive,
  type LaunchPreview,
} from "@/lib/eva/campaign-launch-client";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

// Sexta-feira, 23/10/2026 13:00 em Brasília (16:00 UTC).
const FRIDAY_13H = new Date("2026-10-23T16:00:00.000Z");
const weekWindow = { start: "09:00", end: "18:00", weekdays: [1, 2, 3, 4, 5] };

const preview = (overrides: Partial<LaunchPreview> = {}): LaunchPreview => ({
  campaignId: "c1",
  empresaId: "e1",
  name: "Piloto Mobi B2C MEI - Curitiba",
  status: "pending",
  approvalStatus: "draft",
  pauseCode: null,
  agent: {
    id: "a4",
    name: "Agente 4",
    status: "active",
    personaName: "Eva",
    companyName: "MobiMedical",
  },
  messages: ["Oi {{nome_contato}}, aqui é a {{nome_agente}} da {{empresa}}."],
  contacts: { total: 50, pending: 50, processing: 0, sent: 0, unknown: 0 },
  chips: [
    {
      deviceId: "d1",
      name: "chip01",
      phoneNumber: "5541999990001",
      status: "connected",
      provider: "uazapi",
      connected: true,
      assigned: true,
      stage: null,
      sends: true,
      dailyLimit: 200,
      sentToday: 0,
      remainingToday: 200,
      replyScope: { kind: "receptive", scopeId: "s1", expiresAt: "2027-01-01T03:00:00.000Z" },
    },
    {
      deviceId: "d2",
      name: "chip02",
      phoneNumber: null,
      status: "connected",
      provider: "uazapi",
      connected: true,
      assigned: true,
      stage: null,
      sends: true,
      dailyLimit: 200,
      sentToday: 0,
      remainingToday: 200,
      replyScope: { kind: "receptive", scopeId: "s2", expiresAt: "2027-01-01T03:00:00.000Z" },
    },
  ],
  sendingChips: 2,
  intervalSeconds: 180,
  paceSeconds: 90,
  dailyCapacity: 400,
  remainingToday: 400,
  window: { ...weekWindow, timezone: "America/Sao_Paulo", openNow: true },
  scheduledAt: null,
  optOut: { total: 3, last24h: 0, previous24h: 0, limit: 2 },
  effects: { whatsappAllowed: true, replyAllowed: true, whatsappMode: "allowlist" },
  lastLaunch: null,
  checks: [],
  blocked: false,
  ownerCanLaunch: true,
  generatedAt: FRIDAY_13H.toISOString(),
  ...overrides,
});

describe("estimateFinish", () => {
  it("50 contacts, 2 chips at 180 s each, finish the same afternoon", () => {
    const finish = estimateFinish({
      pending: 50,
      paceSeconds: 90,
      remainingToday: 400,
      dailyCapacity: 400,
      window: weekWindow,
      now: FRIDAY_13H,
    });
    // 49 gaps of 90 s after the first message at 13:00 = 14:13:30.
    expect(finish?.toISOString()).toBe("2026-10-23T17:13:30.000Z");
  });

  it("starts at the window opening when launched before 09:00", () => {
    const finish = estimateFinish({
      pending: 1,
      paceSeconds: 90,
      remainingToday: 10,
      dailyCapacity: 10,
      window: weekWindow,
      now: new Date("2026-10-23T10:00:00.000Z"), // 07:00 em Brasília, sexta
    });
    expect(finish?.toISOString()).toBe("2026-10-23T12:00:00.000Z");
  });

  it("skips the weekend and the closed window", () => {
    const finish = estimateFinish({
      pending: 3,
      paceSeconds: 60,
      remainingToday: 100,
      dailyCapacity: 100,
      window: weekWindow,
      now: new Date("2026-10-23T21:30:00.000Z"), // sexta 18:30 em Brasília
    });
    // Segunda 26/10, 09:00 + 2 min.
    expect(finish?.toISOString()).toBe("2026-10-26T12:02:00.000Z");
  });

  it("spills to the next day when today's quota runs out", () => {
    const finish = estimateFinish({
      pending: 5,
      paceSeconds: 60,
      remainingToday: 2,
      dailyCapacity: 3,
      window: { start: "09:00", end: "18:00", weekdays: [1, 2, 3, 4, 5, 6, 7] },
      now: FRIDAY_13H,
    });
    // 2 hoje; 3 no sábado a partir das 09:00 -> 09:02.
    expect(finish?.toISOString()).toBe("2026-10-24T12:02:00.000Z");
  });

  it("returns null when nothing can go out", () => {
    expect(
      estimateFinish({
        pending: 5,
        paceSeconds: 90,
        remainingToday: 0,
        dailyCapacity: 0,
        window: weekWindow,
      }),
    ).toBeNull();
    expect(
      estimateFinish({
        pending: 5,
        paceSeconds: 0,
        remainingToday: 5,
        dailyCapacity: 5,
        window: weekWindow,
      }),
    ).toBeNull();
  });

  it("is done right away with nothing pending", () => {
    expect(
      estimateFinish({
        pending: 0,
        paceSeconds: 90,
        remainingToday: 0,
        dailyCapacity: 0,
        window: weekWindow,
        now: FRIDAY_13H,
      }),
    ).toEqual(FRIDAY_13H);
  });
});

describe("textos para o dono", () => {
  it("formats durations and pace", () => {
    expect(formatDuration(45)).toBe("45 s");
    expect(formatDuration(90)).toBe("1 min 30 s");
    expect(formatDuration(3_600 * 2 + 60 * 15)).toBe("2 h 15 min");
    expect(describePace(90, 180, 2)).toBe("1 mensagem a cada 1 min 30 s (2 chips, 3 min por chip)");
    expect(describePace(180, 180, 1)).toBe("1 mensagem a cada 3 min (3 min por chip)");
  });

  it("formats the finish relative to today", () => {
    expect(formatFinish(new Date("2026-10-23T17:13:30.000Z"), FRIDAY_13H)).toBe("hoje às 14:13");
    expect(formatFinish(new Date("2026-10-24T12:00:00.000Z"), FRIDAY_13H)).toBe("amanhã às 09:00");
    expect(formatFinish(null)).toContain("sem previsão");
  });

  it("renders the message with an example contact", () => {
    expect(renderMessagePreview(preview().messages[0], preview().agent)).toBe(
      "Oi Maria, aqui é a Eva da MobiMedical.",
    );
  });

  it("summarizes what goes out, to how many, through which chips, pace and finish", () => {
    expect(launchSummary(preview(), FRIDAY_13H)).toBe(
      "50 contato(s) · por 2 chip(s) (chip01, chip02) · 1 mensagem a cada 1 min 30 s (2 chips, 3 min por chip) · término previsto hoje às 14:13",
    );
  });

  it("labels the reply scope of a chip", () => {
    expect(replyScopeLabel(null)).toBe("Sem escopo de resposta");
    expect(
      replyScopeLabel({ kind: "campaign", scopeId: "s", expiresAt: "2026-10-30T15:00:00.000Z" }),
    ).toBe("IA responde esta campanha até 30/10");
  });
});

describe("checagens e erros", () => {
  it("only the owner with nothing blocking can launch", () => {
    expect(canLaunch(preview())).toBe(true);
    expect(canLaunch(preview({ ownerCanLaunch: false }))).toBe(false);
    const blocked = preview({
      blocked: true,
      checks: [{ code: "no_connected_chip", level: "block", message: "Nenhum chip" }],
    });
    expect(canLaunch(blocked)).toBe(false);
    expect(blockingChecks(blocked)).toHaveLength(1);
    // Warnings never block.
    expect(
      canLaunch(preview({ checks: [{ code: "warmup_enabled", level: "warning", message: "" }] })),
    ).toBe(true);
  });

  it("points each blocker to where it is solved", () => {
    expect(
      checkActionHref({ code: "chip_offline", level: "warning", message: "", deviceId: "d9" }),
    ).toBe("/devices?reconectar=d9");
    expect(checkActionHref({ code: "reply_scope_missing", level: "block", message: "" })).toBe(
      "/integracoes",
    );
    expect(checkActionHref({ code: "no_connected_chip", level: "block", message: "" })).toBe(
      "/devices",
    );
    expect(checkActionHref({ code: "warmup_enabled", level: "warning", message: "" })).toBeNull();
  });

  it("translates database errors and never leaks raw SQL", () => {
    expect(explainLaunchError(new Error("campaign_launch_blocked:optout_rising"))).toContain(
      "Os opt-outs subiram",
    );
    expect(
      explainLaunchError(
        new Error("campaign_launch_blocked:no_connected_chip,reply_scope_missing"),
      ),
    ).toBe(
      "Disparo bloqueado: nenhum chip conectado; falta escopo de resposta em algum chip. Nada foi enviado.",
    );
    expect(explainLaunchError(new Error("whatsapp_scope_admin_c_level_required"))).toContain(
      "Só o dono",
    );
    expect(explainLaunchError(new Error('relation "x" does not exist'))).toBe(
      "Não foi possível concluir. Nada foi enviado.",
    );
  });
});

describe("painel ao vivo", () => {
  const live = (overrides: Partial<CampaignLive> = {}): CampaignLive => ({
    campaignId: "c1",
    name: "Piloto",
    status: "running",
    pauseCode: null,
    errorMessage: null,
    startedAt: FRIDAY_13H.toISOString(),
    completedAt: null,
    intervalSeconds: 180,
    paceSeconds: 90,
    connectedChips: 2,
    window: weekWindow,
    totals: {
      total: 50,
      pending: 30,
      processing: 0,
      sent: 18,
      replied: 3,
      failed: 2,
      unknown: 0,
      cancelled: 0,
      optOut: 1,
      lastSentAt: null,
    },
    chips: [],
    launch: null,
    generatedAt: FRIDAY_13H.toISOString(),
    ...overrides,
  });

  it("computes progress, reply and opt-out rates and the remaining queue", () => {
    const summary = summarizeLive(live(), FRIDAY_13H);
    expect(summary.progress).toBe(40);
    expect(summary.replyRate).toBe(17);
    expect(summary.optOutRate).toBe(6);
    expect(summary.remaining).toBe(30);
    expect(summary.finish?.toISOString()).toBe("2026-10-23T16:43:30.000Z");
  });

  it("has no finish estimate while paused", () => {
    expect(summarizeLive(live({ status: "paused" }), FRIDAY_13H).finish).toBeNull();
  });
});

describe("contratos de segurança", () => {
  const migration = read("supabase/migrations/20261024270400_eva_campaign_launch_control.sql");

  it("launch is owner-only and re-checks under lock", () => {
    expect(migration).toMatch(
      /v_actor := private\.eva_whatsapp_scope_admin_actor\(v_campaign\.empresa_id\)/,
    );
    expect(migration).toMatch(/where id = p_campaign_id for update/);
    expect(migration).toContain("campaign_launch_blocked:%");
    expect(migration).toContain("'optout_rising'");
  });

  it("grants only to authenticated and keeps helpers private with RLS on the journal", () => {
    for (const fn of [
      "eva_campaign_launch_preview(uuid)",
      "eva_campaign_launch(uuid, integer, text)",
      "eva_campaign_live(uuid)",
    ]) {
      expect(migration).toContain(`revoke all on function public.${fn} from public, anon;`);
      expect(migration).toContain(`grant execute on function public.${fn} to authenticated;`);
    }
    expect(migration).toContain(
      "alter table private.eva_campaign_launches enable row level security;",
    );
    expect(migration).toContain(
      "revoke all on table private.eva_campaign_launches from public, anon, authenticated;",
    );
  });

  it("never turns on a flag, provider or effect", () => {
    expect(migration).not.toMatch(/insert into private\.eva_external_effect/i);
    expect(migration).not.toMatch(/update private\.eva_external_effect/i);
    expect(migration).not.toMatch(/eva_feature_flag_overrides/);
    expect(migration).not.toMatch(/net\.http_post|http_request/);
  });

  it("the opt-out guard can never break the opt-out insert", () => {
    expect(migration).toMatch(
      /exception when others then\s+raise warning 'eva_campaign_optout_guard skipped: %', sqlerrm;/,
    );
  });

  it("legacy start buttons go through the launch panel", () => {
    expect(read("src/pages/BlastDetailPage.tsx")).not.toContain('invoke("start-blast"');
    expect(read("src/pages/BlastDetailPage.tsx")).toContain("<CampaignLaunchPanel");
  });
});
