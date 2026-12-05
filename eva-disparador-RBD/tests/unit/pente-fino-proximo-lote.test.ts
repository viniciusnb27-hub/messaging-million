import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import {
  isCampaignScopedDenial,
  isPreviousDeliveryDenial,
} from "../../supabase/functions/_shared/blastDeviceRotation";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("pente fino, próximo lote", () => {
  it("chargeback em aberto segura o repasse só com a flag desligada por padrão", async () => {
    const sql = await read(
      "supabase/migrations/20261120100000_eva_pente_payout_chargeback_hold.sql",
    );
    expect(sql).toContain("('eva.bank_payout_chargeback_hold', false, '{}'::jsonb)");
    expect(sql).toContain(
      "coalesce(private.eva_chips_flag(e.empresa_id, 'eva.bank_payout_chargeback_hold'), false)",
    );
    // A função continua com as travas de antes (comissão ganha, não revertida, sem falha da ponte).
    for (const guard of [
      "s.status = 'earned'",
      "s.reversed_at is null",
      "private.eva_bank_bridge_failures",
    ]) {
      expect(sql).toContain(guard);
    }
    expect(sql).not.toMatch(/update\s+public\.eva_finance_payouts/i);
  });

  it("o lembrete de vídeo devolve o claim só quando o provedor não foi chamado", async () => {
    const cron = await read("supabase/functions/appointment-reminders-cron/index.ts");
    expect(cron).toContain('rpc("eva_whatsapp_consulta_lembrete_release"');
    expect(cron).toMatch(
      /device\.status !== "connected"\) \{\s*\/\/[^\n]*\n\s*await releaseVideoReminder/,
    );
    expect(cron).toMatch(
      /videoReminderFailedBeforeSend\(error\)\) \{\s*await releaseVideoReminder/,
    );
    // Erro sem código, timeout ou 5xx pode vir depois de o provedor aceitar: não solta o claim.
    expect(cron).not.toMatch(
      /reminderFailureOutcome\(error\) === "retry"\) \{\s*await releaseVideoReminder/,
    );
    const sql = await read(
      "supabase/migrations/20261120100100_eva_pente_lembrete_video_release.sql",
    );
    expect(sql).toContain("s.reminder_sent_at > now() - interval '10 minutes'");
    expect(sql).toContain("to service_role");
    expect(sql).toContain("from public, anon, authenticated");
  });

  it("tentativa anterior aberta é reconhecida e o isolamento nasce desligado", async () => {
    for (const reason of [
      "previous_delivery_reserved",
      "previous_delivery_unknown",
      "previous_delivery_confirmed",
    ]) {
      expect(isPreviousDeliveryDenial(reason)).toBe(true);
      // Sem a flag o caminho antigo (pausa da campanha) continua valendo.
      expect(isCampaignScopedDenial(reason)).toBe(true);
    }
    expect(isPreviousDeliveryDenial("reservation_unavailable")).toBe(false);
    expect(isPreviousDeliveryDenial(null)).toBe(false);
    const processor = await read("supabase/functions/blast-processor/index.ts");
    expect(processor).toContain('Deno.env.get("EVA_BLAST_PREVIOUS_DELIVERY_ISOLATE") === "true"');
  });

  it("recuperação de senha não reaproveita desafio que gastou as 5 tentativas", async () => {
    const sql = await read(
      "supabase/migrations/20261120100200_eva_pente_recuperacao_senha_desafio_travado.sql",
    );
    expect(sql).toContain("x.verification_attempts>=5");
    expect(sql).toContain("x.verification_attempts<5");
    expect(sql).toContain("x.created_at>now()-interval '1 hour')>=3");
    expect(sql.indexOf("set status='REVOKED'")).toBeLessThan(sql.indexOf("select x.id into cid"));
  });
});
