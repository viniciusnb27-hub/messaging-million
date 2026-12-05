import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { isConversationDisinterest } from "../../supabase/functions/_shared/optout.ts";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

// CRM-14 (bateria 23/10): o follow-up fechava conversa por substring ("para" em
// "parabéns") e um 423 derrubava o tick inteiro.
describe("followup-cron closes only real refusals", () => {
  it.each(["Parabéns pelo atendimento!", "Quero para minha família", "não quero pagar caro"])(
    "keeps following up after: %s",
    (message) => expect(isConversationDisinterest(message)).toBe(false),
  );

  it.each(["PARA", "não, obrigado", "Não tenho interesse", "sair"])("closes after: %s", (message) =>
    expect(isConversationDisinterest(message)).toBe(true),
  );

  it("keeps the legacy cron retired and the engine on the shared classifier", async () => {
    const legacy = await readProjectFile("supabase/functions/followup-cron/index.ts");
    expect(legacy).toContain('skipped: "retired"');
    expect(legacy).not.toContain("deliverTextMessage");
    const engine = await readProjectFile("supabase/functions/followup-engine/index.ts");
    expect(engine).toContain("isConversationDisinterest(");
    expect(engine).not.toContain("disinterestPhrases");
  });
});
