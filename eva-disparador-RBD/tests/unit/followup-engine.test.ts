import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { renderFollowupTemplate } from "../../supabase/functions/_shared/followup-engine.ts";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("followup-engine template", () => {
  it("fills name and link and tidies spaces", () => {
    expect(
      renderFollowupTemplate("Oi{{nome}}! Pague: {{link}} .", {
        nome: " Ana",
        link: "https://x.test/p",
      }),
    ).toBe("Oi Ana! Pague: https://x.test/p.");
  });

  it("drops the name cleanly when unknown", () => {
    expect(renderFollowupTemplate("Oi{{nome}}! Tudo bem?", {})).toBe("Oi! Tudo bem?");
  });

  it("fills the ad lead campaign and offer, and leaves unknown braces alone", () => {
    expect(
      renderFollowupTemplate("Oi{{nome}}, vi que você pediu {{ oferta }} em {{campanha}}. {{x}}", {
        nome: " Ana",
        campanha: "Consulta grátis",
        oferta: "sua consulta grátis",
      }),
    ).toBe("Oi Ana, vi que você pediu sua consulta grátis em Consulta grátis. {{x}}");
  });
});

describe("followup-engine contract", () => {
  it("is off by default in the scheduler and reserves the touch before sending", async () => {
    const scheduler = await readProjectFile("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain('env.EVA_FOLLOWUP_ENGINE_ENABLED === "true"');
    expect(scheduler).toContain("config.followupEngineEnabled");
    const source = await readProjectFile("supabase/functions/followup-engine/index.ts");
    expect(source.indexOf("await claim(")).toBeLessThan(
      source.indexOf("await deliverTextMessage("),
    );
    expect(source).toContain("isConversationDisinterest(");
    expect(source).toContain("readBlacklistRows(");
    expect(source).toContain('source: "followup"');
  });

  it("retires the legacy cron: it answers 200 and never reads a conversation or sends", async () => {
    const legacy = await readProjectFile("supabase/functions/followup-cron/index.ts");
    expect(legacy).toContain('skipped: "retired"');
    expect(legacy).not.toContain("deliverTextMessage");
    expect(legacy).not.toContain('.from("conversations")');
    expect(legacy).not.toContain("OUTBOUND_MESSAGES_ENABLED");
    // Sem credencial: um segredo interno desalinhado não pode dar 500 num job que não faz nada.
    expect(legacy).not.toContain("requireInternalRequest");
  });

  it("returns the real auth status (401/503) instead of a blanket 500", async () => {
    for (const path of [
      "supabase/functions/followup-engine/index.ts",
      "supabase/functions/appointment-reminders-cron/index.ts",
    ]) {
      const source = await readProjectFile(path);
      expect(source).toContain("error instanceof HttpError ? error.status : 500");
    }
  });

  it("fails closed: blacklist read errors and the pre-send suppression check block the send", async () => {
    const source = await readProjectFile("supabase/functions/followup-engine/index.ts");
    expect(source).toContain("blError || !blRows");
    expect(source).toContain('"blacklist_unavailable"');
    const check = source.indexOf('"eva_whatsapp_contact_blocked"');
    expect(check).toBeGreaterThan(-1);
    expect(check).toBeLessThan(source.indexOf("await deliverTextMessage("));
    expect(source).toContain("blocked !== false");
  });
});
