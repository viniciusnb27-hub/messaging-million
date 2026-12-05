import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  activeReceptiveAgent,
  explainReplyScopeError,
  expiresInDays,
  receptiveCandidates,
  replyScopeRpcCall,
  scopeIdempotencyKey,
  type ReplyScopeDevice,
} from "@/lib/eva/whatsapp-reply-scopes";

const device: ReplyScopeDevice = {
  deviceId: "dev-1",
  name: "chip01",
  status: "connected",
  productKey: "MOBIMEDICAL",
  receptiveScope: null,
  agents: [
    {
      agentId: "spin",
      name: "SPIN",
      type: "receptive",
      status: "active",
      lifecycle: "draining",
      productKey: "MOBIMEDICAL",
      productMatches: true,
    },
    {
      agentId: "other-product",
      name: "FreeMobi",
      type: "receptive",
      status: "active",
      lifecycle: "draining",
      productKey: "FREEMOBI",
      productMatches: false,
    },
    {
      agentId: "agent4",
      name: "Agente 4",
      type: "prospecting",
      status: "active",
      lifecycle: "active",
      productKey: "MOBIMEDICAL",
      productMatches: true,
    },
  ],
};

describe("WhatsApp reply scope screen helpers", () => {
  it("offers only active receptive agents of the chip product", () => {
    expect(receptiveCandidates(device).map((agent) => agent.agentId)).toEqual(["spin"]);
    expect(activeReceptiveAgent(device)).toBeNull();
  });

  it("rounds the expiry to the minute so a double click reuses the key", () => {
    const now = new Date("2026-10-22T10:15:42.123Z");
    expect(expiresInDays(90, now)).toBe("2027-01-20T10:15:00.000Z");
    const a = scopeIdempotencyKey("renew", "scope-1", expiresInDays(30, now));
    const b = scopeIdempotencyKey(
      "renew",
      "scope-1",
      expiresInDays(30, new Date(now.getTime() + 5000)),
    );
    expect(a).toBe(b);
    expect(a.length).toBeGreaterThanOrEqual(16);
  });

  it("maps each action to its audited RPC", () => {
    const at = "2026-11-01T00:00:00.000Z";
    expect(
      replyScopeRpcCall("emp", {
        kind: "receptive_activate",
        agentId: "spin",
        deviceId: "dev-1",
        expiresAt: at,
        reason: "Dono liga o atendimento",
      }).name,
    ).toBe("eva_whatsapp_receptive_scope_activate");
    expect(
      replyScopeRpcCall("emp", { kind: "scope_renew", scopeId: "s", expiresAt: at, reason: "x" })
        .name,
    ).toBe("eva_whatsapp_reply_scope_renew");
    const allow = replyScopeRpcCall("emp", {
      kind: "campaign_allowlist",
      campaignId: "c",
      expiresAt: at,
      maxAttempts: 1,
      reason: "Dono autoriza",
    });
    expect(allow.name).toBe("eva_whatsapp_campaign_allowlist_authorize");
    expect(allow.args).toMatchObject({
      p_empresa_id: "emp",
      p_campaign_id: "c",
      p_max_attempts: 1,
    });
  });

  it("explains database refusals in plain Portuguese", () => {
    expect(explainReplyScopeError(new Error("whatsapp_scope_admin_c_level_required"))).toContain(
      "dono do EVA Flow",
    );
    expect(
      explainReplyScopeError(new Error("receptive_text_activation_binding_conflict")),
    ).toContain("Outro agente receptivo");
    expect(explainReplyScopeError(new Error("boom"))).toBe(
      "Não foi possível concluir a ação. Nada foi alterado.",
    );
  });

  it("every RPC the screen calls exists in the migration and is granted to authenticated", async () => {
    const sql = await readFile(
      resolve(
        process.cwd(),
        "supabase/migrations/20261023110600_eva_whatsapp_reply_scope_admin.sql",
      ),
      "utf8",
    );
    for (const name of [
      "eva_whatsapp_reply_scope_overview",
      "eva_whatsapp_receptive_scope_activate",
      "eva_whatsapp_reply_scope_renew",
      "eva_whatsapp_campaign_reply_authorize",
      "eva_whatsapp_campaign_allowlist_authorize",
    ]) {
      expect(sql).toContain(`create or replace function public.${name}(`);
      expect(sql).toMatch(
        new RegExp(`grant execute on function public\\.${name}\\([^)]*\\) to authenticated;`),
      );
    }
    expect(sql).not.toMatch(/to anon/);
  });
});
