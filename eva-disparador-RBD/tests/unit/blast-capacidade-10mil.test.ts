import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  campaignPaceSeconds,
  chipCooldownMs,
  chipRestEnabled,
  coolingDevices,
  DEFAULT_THROUGHPUT,
  isMissingRpc,
  isStatusFresh,
  mapWithConcurrency,
  RECOMMENDED_THROUGHPUT_10K,
  resolveBlastThroughputConfig,
  rotateCampaigns,
  targetPaceSeconds,
} from "../../supabase/functions/_shared/blastThroughput";
import { paceSecondsPerMessage } from "../../supabase/functions/_shared/blastDeviceRotation";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");
const processor = read("supabase/functions/blast-processor/index.ts");
const migration = read("supabase/migrations/20261031140300_eva_blast_meta_diaria.sql");

describe("vazão do disparo: configuração", () => {
  it("sem secret, o comportamento é o de antes", () => {
    expect(resolveBlastThroughputConfig({})).toEqual(DEFAULT_THROUGHPUT);
    expect(DEFAULT_THROUGHPUT).toEqual({
      campaignConcurrency: 1,
      minPaceSeconds: 5,
      poolStatusFreshMs: 0,
      poolLoadConcurrency: 1,
      maxRateLimitsPerRun: 1,
      chipHealthPacing: false,
    });
  });

  it("limita os secrets a faixas seguras", () => {
    const config = resolveBlastThroughputConfig({
      EVA_BLAST_CAMPAIGN_CONCURRENCY: "99",
      EVA_BLAST_MIN_PACE_SECONDS: "0",
      EVA_BLAST_POOL_STATUS_FRESH_MS: "9999999",
      EVA_BLAST_POOL_LOAD_CONCURRENCY: "abc",
      EVA_BLAST_MAX_RATE_LIMITS_PER_RUN: "-3",
      EVA_BLAST_CHIP_HEALTH_PACING: "true",
    });
    expect(config).toEqual({
      campaignConcurrency: 8,
      minPaceSeconds: 1,
      poolStatusFreshMs: 300_000,
      poolLoadConcurrency: 1,
      maxRateLimitsPerRun: 1,
      chipHealthPacing: true,
    });
  });

  it("os valores recomendados para 10 mil cabem nas faixas", () => {
    const env = {
      EVA_BLAST_CAMPAIGN_CONCURRENCY: String(RECOMMENDED_THROUGHPUT_10K.campaignConcurrency),
      EVA_BLAST_MIN_PACE_SECONDS: String(RECOMMENDED_THROUGHPUT_10K.minPaceSeconds),
      EVA_BLAST_POOL_STATUS_FRESH_MS: String(RECOMMENDED_THROUGHPUT_10K.poolStatusFreshMs),
      EVA_BLAST_POOL_LOAD_CONCURRENCY: String(RECOMMENDED_THROUGHPUT_10K.poolLoadConcurrency),
      EVA_BLAST_MAX_RATE_LIMITS_PER_RUN: String(RECOMMENDED_THROUGHPUT_10K.maxRateLimitsPerRun),
      EVA_BLAST_CHIP_HEALTH_PACING: "true",
    };
    expect(resolveBlastThroughputConfig(env)).toEqual(RECOMMENDED_THROUGHPUT_10K);
  });
});

describe("vazão do disparo: rodízio e concorrência", () => {
  it("a lista de campanhas começa num ponto diferente a cada tique e ninguém passa fome", () => {
    const campaigns = Array.from({ length: 12 }, (_, i) => `c${i}`);
    const seen = new Set<string>();
    for (let tick = 0; tick < 12; tick++) {
      for (const id of rotateCampaigns(campaigns, tick, 10)) seen.add(id);
    }
    expect(seen.size).toBe(12);
    expect(rotateCampaigns(campaigns, 0, 10)[0]).toBe("c0");
    expect(rotateCampaigns(campaigns, 11, 3)).toEqual(["c11", "c0", "c1"]);
    expect(rotateCampaigns([], 5, 10)).toEqual([]);
  });

  it("roda no máximo N ao mesmo tempo e mantém a ordem do resultado", async () => {
    let active = 0;
    let peak = 0;
    const out = await mapWithConcurrency([5, 1, 3, 2, 4], 2, async (value) => {
      active += 1;
      peak = Math.max(peak, active);
      await new Promise((resolve) => setTimeout(resolve, value));
      active -= 1;
      return value * 10;
    });
    expect(out).toEqual([50, 10, 30, 20, 40]);
    expect(peak).toBe(2);
  });
});

describe("vazão do disparo: ritmo", () => {
  it("com o piso padrão o ritmo é idêntico ao antigo", () => {
    for (const [interval, chips] of [
      [45, 1],
      [45, 8],
      [45, 70],
      [15, 3],
      [120, 70],
    ]) {
      expect(campaignPaceSeconds(interval, chips, 5)).toBe(paceSecondsPerMessage(interval, chips));
    }
  });

  it("o piso configurável deixa 70 chips andarem mais rápido sem nenhum chip passar do intervalo", () => {
    expect(campaignPaceSeconds(45, 70, 2)).toBe(2);
    expect(campaignPaceSeconds(45, 8, 2)).toBe(6);
  });

  it("a meta espalha o que falta pela janela e só desacelera", () => {
    // 10 mil em 9 h de janela: um envio a cada 3,24 s.
    expect(targetPaceSeconds(10_000, 9 * 3600)).toBeCloseTo(3.24, 2);
    expect(campaignPaceSeconds(45, 70, 2, targetPaceSeconds(10_000, 9 * 3600))).toBe(4);
    // Meta folgada não acelera além do ritmo dos chips.
    expect(campaignPaceSeconds(45, 2, 2, 1)).toBe(23);
    expect(targetPaceSeconds(0, 3600)).toBeNull();
    expect(targetPaceSeconds(100, 0)).toBeNull();
    expect(targetPaceSeconds(null, 3600)).toBeNull();
  });

  it("chip com saúde menor descansa mais, com teto de 4×", () => {
    expect(chipCooldownMs(45, 1)).toBe(45_000);
    expect(chipCooldownMs(45, 0.5)).toBe(90_000);
    expect(chipCooldownMs(45, 0.05)).toBe(180_000);
    expect(chipCooldownMs(1, 1)).toBe(5_000);
  });

  it("aponta quem está descansando e quando o primeiro fica livre", () => {
    const now = 1_000_000;
    const pool = [
      { id: "a", health_score: 1 },
      { id: "b", health_score: 0.5 },
      { id: "c", health_score: 1 },
    ];
    const last = new Map([
      ["a", now - 50_000],
      ["b", now - 50_000],
    ]);
    const { cooling, earliestReadyAt } = coolingDevices(pool, last, 45, now);
    expect([...cooling]).toEqual(["b"]);
    expect(earliestReadyAt).toBe(now - 50_000 + 90_000);
  });

  it("status recente do chip dispensa nova pergunta ao provedor", () => {
    const now = Date.parse("2026-10-27T12:00:00Z");
    expect(isStatusFresh("connected", "2026-10-27T11:59:30Z", 60_000, now)).toBe(true);
    expect(isStatusFresh("connected", "2026-10-27T11:58:00Z", 60_000, now)).toBe(false);
    expect(isStatusFresh("disconnected", "2026-10-27T11:59:30Z", 60_000, now)).toBe(false);
    expect(isStatusFresh("connected", "2026-10-27T11:59:30Z", 0, now)).toBe(false);
    expect(isStatusFresh("connected", null, 60_000, now)).toBe(false);
  });

  it("campanhas em paralelo sempre respeitam o descanso do chip", () => {
    expect(chipRestEnabled(DEFAULT_THROUGHPUT)).toBe(false);
    expect(chipRestEnabled({ ...DEFAULT_THROUGHPUT, campaignConcurrency: 4 })).toBe(true);
    expect(chipRestEnabled({ ...DEFAULT_THROUGHPUT, chipHealthPacing: true })).toBe(true);
    // O chip é marcado antes do envio, não depois.
    const marked = processor.indexOf("batch.run.lastSentAt.set(device.id, Date.now());");
    expect(marked).toBeGreaterThan(0);
    expect(marked).toBeLessThan(processor.indexOf("await sendText(device, normalizedPhone"));
  });

  it("reconhece a RPC que ainda não existe", () => {
    expect(isMissingRpc({ code: "PGRST202" })).toBe(true);
    expect(isMissingRpc({ code: "42883" })).toBe(true);
    expect(isMissingRpc({ code: "57014", message: "timeout" })).toBe(false);
    expect(isMissingRpc(null)).toBe(false);
  });
});

describe("blast-processor: contrato da escala", () => {
  it("campanhas em paralelo com lease próprio e rodízio", () => {
    expect(processor).toContain("rotateCampaigns(");
    expect(processor).toContain("mapWithConcurrency(campaigns, throughput.campaignConcurrency");
    expect(processor).toContain("p_job_name: `blast:${campaign.id}`");
  });

  it("um grupo de chips por agente+empresa por chamada, checado em paralelo", () => {
    expect(processor).toContain("loadPoolShared(client, campaign, batch.run)");
    expect(processor).toContain("config.poolLoadConcurrency");
    expect(processor).toContain("isStatusFresh(device.status, device.last_health_check_at");
  });

  it("meta do dia: reserva antes do chip e devolve se o envio não saiu", () => {
    const reserveAt = processor.indexOf("await reserveDailyTarget(client, campaign.id)");
    const chipAt = processor.indexOf('"eva_reserve_authorized_whatsapp_device_dispatch"');
    expect(reserveAt).toBeGreaterThan(0);
    expect(reserveAt).toBeLessThan(chipAt);
    expect(processor).toContain('if (failure.outcome === "rejected") targetConsumed = false;');
    expect(processor).toContain("await releaseDailyTarget(client, campaign.id, target.day);");
    // Meta batida não pausa a campanha.
    const reached = processor.slice(processor.indexOf('if (target.kind === "reached")'));
    expect(reached.slice(0, 400)).not.toContain('status: "paused"');
  });

  it("envio sem confirmação pausa a campanha por padrão; o modo novo só com a env em false", () => {
    expect(processor).toContain('Deno.env.get("EVA_BLAST_UNKNOWN_DELIVERY_PAUSES") !== "false"');
    const refresh = processor.slice(processor.indexOf("async function refreshCampaign"));
    const refreshBody = refresh.slice(0, refresh.indexOf("\n}\n"));
    expect(refreshBody).toContain("if (unknownCount > 0 && unknownDeliveryPausesCampaign()) {");
    expect(refreshBody).toContain('status = "paused"');
    const unknown = processor.slice(processor.indexOf('if (failure.outcome === "unknown") {'));
    const unknownBody = unknown.slice(0, unknown.indexOf("} else if (failure"));
    expect(unknownBody).toContain('status: "delivery_unknown"');
    expect(unknownBody).toContain("if (unknownDeliveryPausesCampaign()) {");
    expect(unknownBody).toContain("} else if (cancellationRequested) {");
    expect(unknownBody).toContain("device.circuit_open_until");
  });

  it("meta do dia batida devolve a tentativa do contato", () => {
    expect(processor).toContain(
      'releaseDispatchClaim("daily_target_reached", ALL_DEVICES_EXHAUSTED_RETRY_MS, true)',
    );
  });

  it("429 tira só o chip e o lote segue até o teto da chamada", () => {
    expect(processor).toContain("batch.run.rateLimits < batch.run.config.maxRateLimitsPerRun");
    expect(processor).toContain('outcome: "provider_rate_limited"');
  });
});

describe("migration da meta diária", () => {
  it("flag nasce desligada e tem dono", () => {
    expect(migration).toMatch(/'eva\.blast_meta_diaria',\s*false/);
    expect(migration).toContain("-- dono:");
  });

  it("reserva e devolução só para o serviço; leitura e configuração para a Diretoria", () => {
    expect(migration).toContain(
      "grant execute on function public.eva_blast_daily_target_reserve(uuid) to service_role;",
    );
    expect(migration).toContain(
      "revoke all on function public.eva_blast_daily_target_reserve(uuid) from public, anon, authenticated;",
    );
    expect(migration).toContain(
      "grant execute on function public.eva_blast_daily_target_release(uuid, date) to service_role;",
    );
    expect(migration).toContain("private.eva_chip_pipeline_require_owner(p_empresa_id)");
    expect(migration).toContain("'integrations.read'");
  });

  it("contador atômico: nunca passa da meta", () => {
    expect(migration).toContain("where u.used < v_empresa_target");
    expect(migration).toContain("where u.used < v_campaign_target");
  });
});
