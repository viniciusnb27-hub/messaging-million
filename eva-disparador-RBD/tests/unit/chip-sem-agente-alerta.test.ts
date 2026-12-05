import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

// Contrato de código (a Edge process-message não roda em teste unitário): quando o job é
// pulado por "chip sem agente receptivo", a Edge só registra o alerta da Diretoria. Nada é
// enviado ao cliente e uma falha do registro nunca muda a resposta do job.
const source = readFileSync("supabase/functions/process-message/index.ts", "utf8");
const migration = readFileSync(
  "supabase/migrations/20261109130000_eva_venda_trem_vender.sql",
  "utf8",
);

describe("alerta de chip sem agente receptivo", () => {
  const skipStart = source.indexOf('logEvent("process_message_job_skipped"');
  const skipEnd = source.indexOf('replyScope = campaignReplyContext ? "campaign" : "spontaneous"');
  const skipBlock = source.slice(skipStart, skipEnd);

  it("registra só no caso 'agente não receptivo e sem contexto de campanha'", () => {
    expect(skipBlock).toContain('"eva_chip_sem_agente_registrar"');
    expect(skipBlock).toMatch(
      /if \(agentRepliesEnabled && agent\.type !== "receptive" && !campaignReplyContext\) \{/,
    );
  });

  it("não envia nada ao cliente e responde skipped como antes", () => {
    expect(skipBlock).not.toMatch(/send-message|deliverTextMessage|sendWhatsApp|enqueue/i);
    expect(skipBlock).toContain("skipped: true");
  });

  it("falha do registro é capturada e nunca derruba o job", () => {
    const call = skipBlock.indexOf("eva_chip_sem_agente_registrar");
    expect(skipBlock.lastIndexOf("try {", call)).toBeGreaterThan(-1);
    expect(skipBlock).toContain('logEvent("chip_sem_agente_register_failed"');
  });

  it("o banco só grava com a flag da empresa ligada e nasce desligada", () => {
    expect(migration).toContain("eva.alerta_chip_sem_agente");
    expect(migration).toMatch(
      /not private\.eva_patient_plan_flag\(v_empresa, 'eva\.alerta_chip_sem_agente'\) then\s+return false/,
    );
    expect(migration).toMatch(/\('eva\.alerta_chip_sem_agente', false\)/);
  });

  it("não guarda telefone, nome nem texto de mensagem", () => {
    const table = migration.slice(
      migration.indexOf("create table if not exists private.eva_chip_sem_agente"),
      migration.indexOf("alter table private.eva_chip_sem_agente enable"),
    );
    expect(table).not.toMatch(/phone|contact|name|content|text/i);
  });
});
