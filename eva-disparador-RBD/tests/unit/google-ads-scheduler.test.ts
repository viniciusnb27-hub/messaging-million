import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

describe("Google Ads: agendador", () => {
  const scheduler = readFileSync("scripts/eva-scheduler.mjs", "utf8");

  it("o job só roda com EVA_GOOGLE_ADS_SYNC_ENABLED=true (desligado por padrão)", () => {
    expect(scheduler).toContain('env.EVA_GOOGLE_ADS_SYNC_ENABLED === "true"');
    expect(scheduler).toMatch(/due\(\s*"eva-google-ads-sync",\s*config\.googleAdsSyncEnabled/);
  });

  it("usa o segredo interno e aparece no estado do agendador", () => {
    const secretJobs = scheduler.slice(
      scheduler.indexOf("INTERNAL_SECRET_JOBS"),
      scheduler.indexOf("]);", scheduler.indexOf("INTERNAL_SECRET_JOBS")),
    );
    expect(secretJobs).toContain('"eva-google-ads-sync"');
    expect(scheduler).toMatch(/"eva-google-ads-sync": jobEntry\(\s*config\.googleAdsSyncEnabled/);
  });

  it("inventário aponta o agendador como chamador", () => {
    const inventory = JSON.parse(readFileSync("supabase/functions/inventory.json", "utf8"));
    expect(inventory.functions["eva-google-ads-sync"].caller).toContain(
      "EVA_GOOGLE_ADS_SYNC_ENABLED",
    );
  });
});
