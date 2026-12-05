// Trem 47, F7: worker dos avisos internos (F8 franquia, F14 alertas) pela faixa transacional.
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("eva-whatsapp-avisos contract", () => {
  it("nasce desligado, com segredo interno, lease e envio só pela faixa transacional", async () => {
    const src = await read("supabase/functions/eva-whatsapp-avisos/index.ts");
    expect(src).toContain("requireInternalRequest");
    expect(src).toContain('Deno.env.get("EVA_WHATSAPP_AVISOS_WORKER_ENABLED") !== "true"');
    expect(src).toContain("OUTBOUND_MESSAGES_ENABLED");
    expect(src).toContain("acquire_job_lease");
    expect(src).toContain('transactional: { reason: source.reason, origin: "sistema" }');
    expect(src).toContain("idempotencyKey: `aviso:${source.name}:${aviso.id}:${retryBucket(15)}`");
    // O env do worker vem antes de qualquer leitura de fila ou envio.
    const gate = src.indexOf("EVA_WHATSAPP_AVISOS_WORKER_ENABLED");
    expect(gate).toBeLessThan(src.indexOf("supabase.rpc(source.pick"));
    expect(gate).toBeLessThan(src.indexOf("deliverTextMessage("));
  });

  it("consome as filas do contrato com os motivos internos", async () => {
    const src = await read("supabase/functions/eva-whatsapp-avisos/index.ts");
    for (const name of [
      "eva_franquia_avisos_whatsapp_pegar",
      "eva_franquia_avisos_whatsapp_marcar",
      "eva_sistema_alertas_whatsapp_pegar",
      "eva_sistema_alertas_whatsapp_marcar",
    ])
      expect(src).toContain(`"${name}"`);
    expect(src).toContain('reason: "aviso_vendedor"');
    expect(src).toContain('reason: "sistema"');
  });

  it("lembrete de retorno (F11): consome a fila da clínica e envia com lembrete_consulta", async () => {
    const src = await read("supabase/functions/eva-whatsapp-avisos/index.ts");
    expect(src).toContain('"eva_clinic_return_reminder_claim_due"');
    expect(src).toContain('transactional: { reason: "lembrete_consulta", origin: "sistema" }');
    expect(src).toContain("idempotencyKey: `retorno:${reminder.reminderId}:${retryBucket(30)}`");
    expect(src.indexOf("EVA_WHATSAPP_AVISOS_WORKER_ENABLED")).toBeLessThan(
      src.indexOf("result.retorno = await sendReturnReminders(supabase)"),
    );
    expect(src).toContain("responda SAIR");
  });

  it("link pedido no funil (F4): pagamento = aviso_pagamento, portal = flow_crm, uma vez", async () => {
    const src = await read("supabase/functions/eva-whatsapp-avisos/index.ts");
    expect(src).toContain('"eva_whatsapp_link_requests_claim"');
    expect(src).toContain('"eva_whatsapp_link_request_mark"');
    expect(src).toContain('reason: request.kind === "pagamento" ? "aviso_pagamento" : "flow_crm"');
    expect(src).toContain("idempotencyKey: `link:${request.eventId}:${request.attempt ?? 1}`");
    expect(src).toContain("if (!url || !/^https:\\/\\//i.test(url)) return null;");
  });

  it("recusa passageira (flag, horário, limite, chip) devolve à fila em vez de perder", async () => {
    const src = await read("supabase/functions/eva-whatsapp-avisos/index.ts");
    for (const code of [
      "whatsapp_destination_not_allowed",
      "whatsapp_transactional_outside_window",
      "whatsapp_transactional_contact_daily_limit",
      "whatsapp_transactional_chip_daily_limit",
      "whatsapp_transactional_chip_pool_capacity",
      "device_unavailable",
    ])
      expect(src).toContain(`"${code}"`);
    // Opt-out e número não validado continuam definitivos.
    expect(src).not.toContain('"whatsapp_transactional_destination_opted_out",');
    expect(src).not.toContain('"whatsapp_transactional_destination_whatsapp_not_validated",');
    // Lembrete de retorno: não pega fora da janela e devolve pela RPC da F11.
    const reminders = src.slice(src.indexOf("async function sendReturnReminders"));
    expect(reminders.indexOf("if (!insideSendingWindow()) return counts;")).toBeLessThan(
      reminders.indexOf('"eva_clinic_return_reminder_claim_due"'),
    );
    expect(src).toContain('"eva_clinic_return_reminder_release"');
    // Link: adiado volta pela própria fila; aviso interno: não marca (a fila reentrega).
    expect(src).toContain('isTransientRefusal(code) ? "adiado" : status');
    expect(src).toContain('if (status !== "enviado" && isTransientRefusal(code)) {');
  });

  it("a migration cria a flag dos avisos internos desligada", async () => {
    const sql = await read("supabase/migrations/20261031235500_eva_whatsapp_transacional.sql");
    expect(sql).toMatch(/'eva\.whatsapp_avisos_internos',\s*false/);
    expect(sql).toMatch(/'eva\.whatsapp_transacional',\s*false/);
  });
});

describe("auditoria de venda sem link (V1.1)", () => {
  it("o texto sem {{link}} só vale com reason auditoria_venda; o resto exige link e caminho", async () => {
    const src = await read("supabase/functions/eva-whatsapp-avisos/index.ts");
    const fn = src.slice(src.indexOf("export function proposalDeliveryText"));
    const body = fn.slice(0, fn.indexOf("\n}\n"));
    expect(body).toContain('delivery.reason === "auditoria_venda" && !raw.includes("{{link}}")');
    // A exceção vem antes da checagem do caminho; sem ela, o {{link}} segue obrigatório.
    expect(body.indexOf("auditoria_venda")).toBeLessThan(body.indexOf("{43}"));
    expect(body).toContain('if (!template.includes("{{link}}")) return null;');
  });

  it("o banco só entrega auditoria de produto sem link atrás das duas flags desligadas por padrão", async () => {
    const sql = await read("supabase/migrations/20261113200000_eva_vender_auditoria_produtos.sql");
    expect(sql).toMatch(/'eva\.vender_auditoria_produtos',\s*false/);
    expect(sql).toMatch(/'eva\.vender_auditoria_sem_link',\s*false/);
    expect(sql.match(/-- dono: Ederson/g)?.length).toBe(2);
  });
});
