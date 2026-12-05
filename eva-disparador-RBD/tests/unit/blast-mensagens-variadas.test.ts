import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  proximaJanelaProativa,
  proximoHorarioDeSegmento,
} from "../../supabase/functions/_shared/mensagensVariadasSchedule";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

describe("integração da biblioteca com o blast", () => {
  const processor = read("supabase/functions/blast-processor/index.ts");

  it("busca a biblioteca, aplica a trava do S5 e registra a composição antes de enviar", () => {
    expect(processor).toContain('rpc("eva_mv_contexto_envio"');
    expect(processor).toContain('rpc("eva_mv_registrar_composicao"');
    expect(processor).toContain("recentFingerprints: new Set(recentOpenings.get(device.id) ?? [])");
    const envio = processor.slice(processor.indexOf("deviceLeaseReserved = true;"));
    expect(envio.indexOf("registrarMensagemVariada(")).toBeLessThan(
      envio.indexOf("for (let index = 0; index < sendBodies.length; index++)"),
    );
    expect(processor).toContain("if (!rendered) {");
    expect(processor).toContain("templates: opening.templates");
  });

  it("envia formatos de duas bolhas como mensagens separadas e não repete após envio parcial", () => {
    expect(processor).toContain(
      "const bodies = bolhasVariadas?.length ? bolhasVariadas : [rendered.text]",
    );
    expect(processor).toContain("for (let index = 0; index < sendBodies.length; index++)");
    expect(processor).toContain("providerConfirmed = true");
    expect(processor).toContain('outcome: "confirmed_with_sync_error"');
  });

  it("B2: cada bolha além da 1ª reserva cota do chip antes do envio; sem folga, texto único", () => {
    const envio = processor.slice(processor.indexOf("deviceLeaseReserved = true;"));
    const reserve = envio.indexOf("reserveExtraBubbles(client, device, bodies.length - 1)");
    expect(reserve).toBeGreaterThan(0);
    expect(reserve).toBeLessThan(envio.indexOf("typingPauseBeforeBubble("));
    expect(processor).toContain("sendBodies = [rendered.text];");
    expect(processor).toContain('client.rpc("eva_reserve_device_send_capacity"');
    expect(processor).toContain("device.sent_today += Math.max(1, sentBodies.length);");
  });

  it("B1: bolha seguinte que falha manda o resto (com o SAIR) uma vez, sem reenviar se incerto", () => {
    expect(processor).toContain('const rest = sendBodies.slice(index).join("\\n\\n");');
    expect(processor).toContain('failureFrom(bubbleError).outcome === "unknown"');
    expect(processor).toContain('"blast_bubble_remainder_failed"');
  });

  it("A1: aceita pelo provedor e gravação falhou: fecha a reserva, conta e grava o LGPD", () => {
    const catchBlock = processor.slice(processor.indexOf("} catch (sendError) {"));
    const confirmed = catchBlock.slice(
      0,
      catchBlock.indexOf('outcome: "confirmed_with_sync_error"'),
    );
    expect(confirmed).toContain('await finalizeDeviceLease("confirmed");');
    expect(confirmed).toContain("await recordLgpd(client, campaign.id, contact.id, device.id);");
    expect(confirmed).toContain("batch.run.lastSentAt.set(device.id, Date.now());");
    expect(confirmed).toContain("if (!postSendAccounted) {");
    // A reserva só fecha uma vez, mesmo se o caminho normal já fechou.
    expect(processor).toContain("if (!deviceLeaseReserved || deviceLeaseFinalized) return;");
  });

  it("aplica a janela do segmento depois de carregar o contexto ativo", () => {
    expect(processor).toContain("proximoHorarioDeSegmento(agora, segmentoAtivo.horarios ?? [])");
    expect(processor).toContain('outcome: "outside_segment_window"');
  });
});

describe("janelas proativas de São Paulo", () => {
  it("reutiliza o cálculo puro no motor da fila derivada sem consumir o toque fora da janela", () => {
    const followup = read("supabase/functions/followup-engine/index.ts");
    expect(followup).toContain('from "../_shared/mensagensVariadasSchedule.ts"');
    expect(followup).toContain("const proximaJanela = proximaJanelaProativa(agora)");
    expect(followup.indexOf("proximaJanelaProativa(agora)")).toBeLessThan(
      followup.indexOf("const touchId = await claim(supabase, cand)"),
    );
    expect(followup).toContain('"followup_engine_window_deferred"');
  });

  it("ajusta um follow-up noturno para 8h no dia seguinte", () => {
    const tentativa = new Date("2026-10-27T23:15:00.000Z"); // 20h15 em São Paulo

    expect(proximaJanelaProativa(tentativa).toISOString()).toBe("2026-10-28T11:00:00.000Z");
  });

  it("mantém horário dentro da janela definida para o segmento", () => {
    const tentativa = new Date("2026-10-27T17:30:00.000Z");
    expect(proximoHorarioDeSegmento(tentativa, [{ inicio: "14:00", fim: "17:00" }])).toBe(
      tentativa,
    );
  });
});

describe("formato 8 por campanha no blast", () => {
  const processor = read("supabase/functions/blast-processor/index.ts");

  it("lê formato e marca da campanha e nunca cai no template do agente", () => {
    expect(processor).toContain("mv_formatos, mv_marca");
    expect(processor).toContain("campaign.mv_formatos");
    expect(processor).toContain("marcaValida(campaign.mv_marca)");
    expect(processor).not.toContain("formatos_permitidos");
    expect(processor).toContain('"opening_format8_unavailable"');
    expect(processor.indexOf("forcaFormato8 && !variacao?.composicao")).toBeGreaterThan(0);
    expect(processor).toContain("if (!rendered && forcaFormato8)");
  });

  it("pausa de digitando só antes da 2ª bolha em diante, respeita o prazo do lote e espera fora do UAZAPI", () => {
    expect(processor).toContain("index + 1 < sendBodies.length");
    expect(processor).toContain("batch.deadline");
    const pausa = processor.slice(processor.indexOf("async function typingPauseBeforeBubble("));
    expect(pausa.indexOf("deadline - Date.now()")).toBeGreaterThan(0);
    expect(pausa.indexOf("setTimeout(resolve, waitMs)")).toBeGreaterThan(
      pausa.indexOf('device.provider === "uazapi"'),
    );
  });

  it("aceita lead genérico só quando a campanha força o formato 8", () => {
    expect(processor).toContain("leadFromContact(contact, formatosForcados?.includes(");
  });
});
