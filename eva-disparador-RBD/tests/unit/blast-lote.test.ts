import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  admissionDenialPlan,
  AUTHORIZATION_RETRY_DELAY_MS,
  batchWaitMs,
  BLAST_BATCH_BUDGET_MS,
  BLAST_CAMPAIGN_LEASE_SECONDS,
  MESSAGE_CONTACT_NOT_AUTHORIZED,
  MESSAGE_OWNER_WITHOUT_ACCESS,
  MESSAGE_WHATSAPP_EFFECT_DISABLED,
  reservationDenialPlan,
  resolveBlastBatchConfig,
} from "../../supabase/functions/_shared/blastBatch";
import { blacklistPhoneVariants } from "../../supabase/functions/_shared/blacklist";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

describe("lote do blast-processor", () => {
  it("cabe no timeout mínimo do agendador (30 s) com folga para a resposta", () => {
    expect(BLAST_BATCH_BUDGET_MS).toBeLessThanOrEqual(25_000);
    expect(BLAST_CAMPAIGN_LEASE_SECONDS * 1000).toBeGreaterThan(BLAST_BATCH_BUDGET_MS);
    const scheduler = read("scripts/eva-scheduler.mjs");
    expect(scheduler).toContain("const MIN_REQUEST_TIMEOUT_MS = 30_000;");
  });

  it("espera o ritmo entre envios e encerra quando o próximo só vence depois do prazo", () => {
    const now = 1_000_000;
    expect(batchWaitMs(null, now, now + 20_000)).toBeNull();
    expect(batchWaitMs(Number.NaN, now, now + 20_000)).toBeNull();
    expect(batchWaitMs(now - 5_000, now, now + 20_000)).toBe(0);
    expect(batchWaitMs(now + 5_000, now, now + 20_000)).toBe(5_000);
    expect(batchWaitMs(now + 20_000, now, now + 20_000)).toBeNull();
    expect(batchWaitMs(now + 90_000, now, now + 20_000)).toBeNull();
  });

  it("negativa da pré-checagem: motivo de campanha pausa com aviso; os outros soltam com espera", () => {
    expect(admissionDenialPlan("external_effect_disabled")).toEqual({
      action: "pause",
      pauseCode: "authorization",
      message: MESSAGE_WHATSAPP_EFFECT_DISABLED,
    });
    expect(admissionDenialPlan("owner_membership_inactive")).toEqual({
      action: "pause",
      pauseCode: "membership_revoked",
      message: MESSAGE_OWNER_WITHOUT_ACCESS,
    });
    expect(admissionDenialPlan("campaign_not_running")).toEqual({
      action: "release",
      delayMs: 0,
      outcome: "campaign_state_changed",
    });
    for (const reason of ["claim_lost", "approval_not_current", undefined, 42]) {
      expect(admissionDenialPlan(reason)).toEqual({
        action: "release",
        delayMs: AUTHORIZATION_RETRY_DELAY_MS,
        outcome: "dispatch_not_authorized",
      });
    }
    expect(AUTHORIZATION_RETRY_DELAY_MS).toBeGreaterThanOrEqual(30_000);
  });

  it("negativa na reserva: espera crescente até o teto e depois erro no contato", () => {
    const backoff = (attempt: number) => Math.min(15 * 60, 30 * 2 ** Math.max(0, attempt - 1));
    expect(reservationDenialPlan(1, 5, backoff)).toEqual({ action: "release", delayMs: 30_000 });
    expect(reservationDenialPlan(3, 5, backoff)).toEqual({ action: "release", delayMs: 120_000 });
    expect(reservationDenialPlan(5, 5, backoff)).toEqual({
      action: "error",
      message: MESSAGE_CONTACT_NOT_AUTHORIZED,
    });
    expect(reservationDenialPlan(9, 5, backoff).action).toBe("error");
  });

  it("o processador usa as regras compartilhadas e a repetição busca pelo número", () => {
    const processor = read("supabase/functions/blast-processor/index.ts");
    expect(processor).toContain('from "../_shared/blastBatch.ts"');
    expect(processor).toContain("admissionDenialPlan(admission.reason)");
    expect(processor).toContain("reservationDenialPlan(");
    expect(processor).toContain("batchWaitMs(step.nextDueAt, Date.now(), deadline)");
    expect(processor).toContain("p_lease_seconds: BLAST_CAMPAIGN_LEASE_SECONDS");
    expect(processor).toContain(
      "processCampaign(client, campaign, deadline, batchConfig.maxContacts, run)",
    );
    expect(processor).toContain("resolveBlastBatchConfig(Deno.env.toObject())");
    // Blacklist: consulta pontual pelo destino, não a lista inteira.
    expect(processor).toContain(
      "readBlacklistMatches(client, { user_id: campaign.user_id }, normalizedPhone)",
    );
    expect(processor).not.toContain("readBlacklistRows(");
    // Antes: varredura dos enviados da campanha (limit 2000) a cada mensagem.
    expect(processor).not.toContain(".limit(2000)");
    expect(processor).toContain('.in("phone", [...new Set([normalizedPhone, phoneDigits');
    // O contato solto por autorização indisponível nunca volta com next_attempt_at = agora:
    // a espera padrão de releaseDispatchClaim é a de indisponibilidade.
    expect(processor).toContain("delayMs = AUTHORIZATION_RETRY_DELAY_MS,");
    expect(processor).toContain(
      'releaseDispatchClaim("authorization_unavailable", AUTHORIZATION_RETRY_DELAY_MS)',
    );
  });

  it("vazão configurável por secret, com padrão pequeno e tetos", () => {
    expect(resolveBlastBatchConfig({})).toEqual({
      budgetMs: 20_000,
      maxContacts: 25,
      maxCampaigns: 10,
    });
    expect(
      resolveBlastBatchConfig({
        EVA_BLAST_BATCH_BUDGET_MS: "90000",
        EVA_BLAST_MAX_CONTACTS_PER_RUN: "1000",
        EVA_BLAST_MAX_CAMPAIGNS_PER_RUN: "0",
      }),
    ).toEqual({ budgetMs: 25_000, maxContacts: 200, maxCampaigns: 1 });
    expect(
      resolveBlastBatchConfig({
        EVA_BLAST_BATCH_BUDGET_MS: "abc",
        EVA_BLAST_MAX_CONTACTS_PER_RUN: "",
        EVA_BLAST_MAX_CAMPAIGNS_PER_RUN: "40",
      }),
    ).toEqual({ budgetMs: 20_000, maxContacts: 25, maxCampaigns: 40 });
  });

  it("blacklist: as formas em que o mesmo número costuma estar gravado", () => {
    const variants = blacklistPhoneVariants("5541999999999");
    expect(variants).toEqual(
      expect.arrayContaining([
        "5541999999999",
        "+5541999999999",
        "5541999999999@s.whatsapp.net",
        "41999999999",
        "554199999999",
        "+554199999999",
        "4199999999",
      ]),
    );
    expect(new Set(variants).size).toBe(variants.length);
    // Fixo (sem o 9 depois do DDD) não ganha a forma "sem nono dígito".
    expect(blacklistPhoneVariants("5541333333333")).not.toContain("554133333333");
    expect(blacklistPhoneVariants("")).toEqual([]);
  });
});
