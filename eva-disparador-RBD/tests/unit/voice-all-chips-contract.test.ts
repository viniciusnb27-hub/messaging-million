import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const sql = readFileSync("supabase/migrations/20261107135000_eva_voice_todos_os_chips.sql", "utf8");

describe("voz por empresa, não por chip", () => {
  it("a política de resposta não depende mais da lista de chips", () => {
    expect(sql).not.toMatch(/v_config\s*->\s*'device_ids'/);
    expect(sql).toContain("assignment.released_at is null");
    expect(sql).toContain("'device_not_eligible'");
    expect(sql).toContain("'policy_disabled'");
  });

  it("a transcrição não exige escopo por chip e mantém as travas da conversa", () => {
    expect(sql).not.toMatch(/(from|join)\s+private\.eva_whatsapp_agent_reply_scopes/);
    for (const guard of [
      "conversation.agent_paused = false",
      "conversation.campaign_id is null",
      "agent.type = 'receptive'",
      "'whatsapp_agent_reply', p_empresa_id",
    ]) {
      expect(sql).toContain(guard);
    }
  });

  it("não liga flag nem altera escopos", () => {
    expect(sql).not.toMatch(/(update|insert into)\s+private\.eva_feature_flag/);
    expect(sql).not.toMatch(/(update|insert into)\s+private\.eva_whatsapp_agent_reply_scopes/);
  });
});
