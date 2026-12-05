import { describe, expect, it } from "vitest";
import fs from "node:fs";
import path from "node:path";
import {
  chipCooldownMs,
  composeOpening,
  coolingChips,
  expandSpintax,
  hasOptOutInstruction,
  humanizeDelayMs,
  humanPaceMs,
  isInsideHardSendWindow,
  lintOpeningTemplates,
  minutesInSaoPaulo,
  OPENING_MAX_CHARS,
  OPT_OUT_FOOTER,
  rememberOpening,
  renderOpening,
  secondsUntilHardSendWindow,
  spintaxVariantCount,
  textFingerprint,
} from "../../supabase/functions/_shared/blastCompliance";
import {
  COMPLAINT_REASON,
  isComplaintMessage,
  isInboundOptoutRequest,
} from "../../supabase/functions/_shared/optout";

const root = path.resolve(__dirname, "../..");
const read = (file: string) => fs.readFileSync(path.join(root, file), "utf8");

/** Gerador pseudo-aleatório determinístico (mulberry32) para testes estáveis. */
function seeded(seed: number) {
  let state = seed;
  return () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

describe("spintax", () => {
  it("expande {a|b|c}, inclusive aninhado, e deixa {{variavel}} e {texto} como estão", () => {
    const first = (options: string[]) => options[0];
    expect(expandSpintax("Oi, {tudo bem|como vai}?", first)).toBe("Oi, tudo bem?");
    expect(expandSpintax("{a|{b|c}}", (options) => options[options.length - 1])).toBe("c");
    expect(expandSpintax("Olá {{nome_contato}} {texto}", first)).toBe(
      "Olá {{nome_contato}} {texto}",
    );
  });

  it("conta as combinações e um texto malformado nunca trava", () => {
    expect(spintaxVariantCount("sem variação")).toBe(1);
    expect(spintaxVariantCount("{a|b} {c|d|e}")).toBe(6);
    expect(expandSpintax("{a|{b|", () => "x")).toBe("{a|{b|");
  });

  it("sorteia opções diferentes ao longo de vários envios", () => {
    const random = seeded(7);
    const seen = new Set<string>();
    for (let index = 0; index < 40; index++) {
      seen.add(
        expandSpintax(
          "{Oi|Olá|Bom dia}, {tudo bem|como vai}?",
          (options) => options[Math.floor(random() * options.length)],
        ),
      );
    }
    expect(seen.size).toBeGreaterThanOrEqual(4);
  });
});

describe("primeira mensagem: identificação, saída fácil e tamanho", () => {
  it("acrescenta a empresa (depois da saudação) e o 'responda SAIR' quando faltam", () => {
    const composed = composeOpening("Oi, tudo bem? Posso falar de saúde para a sua equipe?", {
      agentName: "Ana",
      companyName: "Yatta Saúde",
    });
    expect(composed.addedIdentification).toBe(true);
    expect(composed.addedExit).toBe(true);
    expect(composed.text).toBe(
      `Oi, tudo bem? Aqui é Ana, da Yatta Saúde. Posso falar de saúde para a sua equipe?\n\n${OPT_OUT_FOOTER}`,
    );
    expect(composed.issues).toEqual([]);
  });

  it("não duplica o que já está no texto (empresa sem acento ou caixa diferente, SAIR)", () => {
    const text = "Aqui é a Ana da YATTA SAUDE. Quer saber mais? Responda SAIR para parar.";
    const composed = composeOpening(text, { companyName: "Yatta Saúde" });
    expect(composed.addedIdentification).toBe(false);
    expect(composed.addedExit).toBe(false);
    expect(composed.text).toBe(text);
    expect(hasOptOutInstruction("responda sair")).toBe(true);
    expect(hasOptOutInstruction("pare de receber")).toBe(false);
  });

  it("aponta o que não dá para consertar: vazio, longo e empresa desconhecida", () => {
    expect(composeOpening("   ", { companyName: "Yatta" }).issues).toEqual(["empty"]);
    expect(composeOpening("Olá! " + "x".repeat(400), { companyName: "Yatta" }).issues).toEqual([
      "too_long",
    ]);
    expect(composeOpening("Olá, tudo bem?", {}).issues).toEqual(["no_company_identification"]);
    expect(OPENING_MAX_CHARS).toBe(320);
  });

  it("confere todos os modelos no pior caso de spintax", () => {
    const ok = lintOpeningTemplates(["Oi! {Posso ajudar|Quero ajudar} sua equipe?"], {
      companyName: "Yatta",
    });
    expect(ok).toEqual({ ok: true, issues: [] });
    const longest = lintOpeningTemplates(["Oi! {curto|" + "y".repeat(400) + "}"], {
      companyName: "Yatta",
    });
    expect(longest.ok).toBe(false);
    expect(longest.issues).toContain("too_long");
    expect(lintOpeningTemplates([], { companyName: "Yatta" }).issues).toEqual(["empty"]);
  });
});

describe("variação sem repetir texto idêntico", () => {
  const templates = [
    "Oi {{nome_contato}}! {Vi|Notei|Soube} que a sua empresa {pode ter|talvez tenha|deve ter} benefícios de saúde.",
    "Olá, {{nome_contato}}. {Podemos|Posso|Dá para} conversar {hoje|nesta semana|rapidinho} sobre saúde para a sua equipe?",
  ];
  const context = { agentName: "Ana", companyName: "Yatta", contactName: "Paula" };

  it("evita o último modelo e os textos recentes do mesmo chip", () => {
    const random = seeded(11);
    const recent = new Map<string, string[]>();
    let last: number | null = null;
    let repeated = 0;
    const texts = new Set<string>();
    for (let index = 0; index < 30; index++) {
      const rendered = renderOpening({
        templates,
        context,
        recentFingerprints: new Set(recent.get("chip-1") ?? []),
        lastVariationIndex: last,
        random,
      });
      expect(rendered).not.toBeNull();
      if (!rendered) return;
      if (rendered.repeated) repeated += 1;
      if (last !== null) expect(rendered.variationIndex).not.toBe(last);
      last = rendered.variationIndex;
      rememberOpening(recent, "chip-1", rendered.fingerprint);
      texts.add(rendered.text);
      expect(rendered.text).toContain("Paula");
      expect(rendered.text).toContain("Yatta");
      expect(hasOptOutInstruction(rendered.text)).toBe(true);
    }
    expect(texts.size).toBeGreaterThanOrEqual(10);
    // 18 combinações e memória de 6 textos por chip: não sobra repetição.
    expect(repeated).toBe(0);
  });

  it("lembra só os últimos textos do chip", () => {
    const memory = new Map<string, string[]>();
    for (let index = 0; index < 10; index++) rememberOpening(memory, "chip-1", `h${index}`, 3);
    expect(memory.get("chip-1")).toEqual(["h7", "h8", "h9"]);
    expect(textFingerprint("Olá  Mundo")).toBe(textFingerprint("ola mundo"));
  });

  it("sem modelos não monta nada", () => {
    expect(renderOpening({ templates: ["  "], context })).toBeNull();
  });
});

describe("ritmo humano", () => {
  it("o intervalo varia de 0,6x a 1,7x, com pausas ocasionais, e respeita piso e teto", () => {
    const random = seeded(3);
    const values = Array.from({ length: 2000 }, () => humanizeDelayMs(60_000, random));
    expect(Math.min(...values)).toBeGreaterThanOrEqual(36_000);
    expect(Math.max(...values)).toBeLessThanOrEqual(15 * 60_000);
    expect(new Set(values).size).toBeGreaterThan(1500);
    const normal = values.filter((value) => value <= 60_000 * 1.7 + 1);
    expect(normal.length / values.length).toBeGreaterThan(0.9);
    expect(values.some((value) => value >= 60_000 * 3)).toBe(true);
    expect(humanizeDelayMs(1_000, () => 0.5)).toBe(5_000);
    expect(humanizeDelayMs(Number.NaN, () => 0.5)).toBeGreaterThan(0);
  });

  it("o ritmo da campanha divide o intervalo do dono pelos chips conectados", () => {
    const flat = () => 0.5;
    const one = humanPaceMs(45, 1, flat);
    const three = humanPaceMs(45, 3, flat);
    expect(one).toBeGreaterThan(three);
  });

  it("cada chip espera de 50% a 100% do intervalo, com piso de 15 s", () => {
    expect(chipCooldownMs(60, () => 0)).toBe(30_000);
    expect(chipCooldownMs(60, () => 0.999)).toBeGreaterThanOrEqual(59_000);
    expect(chipCooldownMs(5, () => 0)).toBe(15_000);
    expect(chipCooldownMs(Number.NaN, () => 0)).toBeGreaterThanOrEqual(15_000);
  });

  it("separa os chips ainda no intervalo e diz quando o primeiro volta", () => {
    const now = 1_000_000;
    const last = new Map([
      ["a", now - 10_000],
      ["b", now - 50_000],
    ]);
    const result = coolingChips(["a", "b", "c"], last, 30_000, now);
    expect([...result.cooling]).toEqual(["a"]);
    expect(result.nextReadyInMs).toBe(20_000);
    expect(coolingChips(["c"], last, 30_000, now)).toEqual({
      cooling: new Set(),
      nextReadyInMs: null,
    });
  });
});

describe("janela dura 8h às 20h (Brasília)", () => {
  // Brasília é UTC-3 o ano todo (sem horário de verão desde 2019).
  it.each([
    ["2026-10-26T10:59:00Z", 7 * 60 + 59, false],
    ["2026-10-26T11:00:00Z", 8 * 60, true],
    ["2026-10-26T18:30:00Z", 15 * 60 + 30, true],
    ["2026-10-26T22:59:00Z", 19 * 60 + 59, true],
    ["2026-10-26T23:00:00Z", 20 * 60, false],
    ["2026-10-26T03:00:00Z", 0, false],
  ])("%s é %i minutos do dia e dentro=%s", (iso, minutes, inside) => {
    expect(minutesInSaoPaulo(new Date(iso))).toBe(minutes);
    expect(isInsideHardSendWindow(new Date(iso))).toBe(inside);
  });

  it.each([
    ["2026-10-26T15:00:00Z", 0],
    ["2026-10-26T10:59:30Z", 30],
    ["2026-10-26T03:00:00Z", 8 * 3600],
    ["2026-10-26T23:00:00Z", 12 * 3600],
    ["2026-10-27T02:59:00Z", 8 * 3600 + 60],
  ])("de %s até abrir a janela faltam %i segundos", (iso, seconds) => {
    expect(secondsUntilHardSendWindow(new Date(iso))).toBe(seconds);
  });
});

describe("descadastro e denúncia", () => {
  it.each([
    "SAIR",
    "pare",
    "não quero receber",
    "vou denunciar vocês",
    "isso é spam",
    "vou chamar o Procon",
    "vou te bloquear",
    "Denúncia no WhatsApp",
  ])("'%s' encerra o contato na hora", (message) => {
    expect(isInboundOptoutRequest(message)).toBe(true);
  });

  it("denúncia leva o motivo que o banco lê para pausar o chip", () => {
    expect(isComplaintMessage("vou denunciar")).toBe(true);
    expect(isComplaintMessage("sair")).toBe(false);
    expect(COMPLAINT_REASON.startsWith("Reclama")).toBe(true);
    const source = read("supabase/functions/_shared/optout.ts");
    expect(source).toContain(
      "p_reason: isComplaintMessage(input.content) ? COMPLAINT_REASON : OPTOUT_REASON",
    );
  });

  it("conversa comum não vira descadastro", () => {
    for (const message of [
      "quanto custa?",
      "quero marcar consulta",
      "pode me ligar amanhã",
      "me tira uma dúvida",
    ]) {
      expect(isInboundOptoutRequest(message)).toBe(false);
    }
  });
});

describe("contrato do processador e da migration de disparo seguro", () => {
  const processor = read("supabase/functions/blast-processor/index.ts");
  const migration = read("supabase/migrations/20261028310000_eva_disparo_seguro.sql");

  it("o processador confere a janela dura, o status do cliente e monta a abertura com o chip escolhido", () => {
    expect(processor).toContain("isInsideHardSendWindow()");
    expect(processor).toContain('"eva_blast_contact_client_gate"');
    expect(processor).toContain("renderOpening({");
    expect(processor).toContain('"eva_blast_lgpd_record"');
    expect(processor).toContain('"eva_chip_reputation_check"');
    expect(processor).toContain('"eva_chip_blast_paused_ids"');
    expect(processor).toContain('"eva_chip_reputation_release_expired"');
    // O contato bloqueado (opt-out) continua sendo checado antes do cliente.
    expect(processor.indexOf("contactBlocked !== false")).toBeLessThan(
      processor.indexOf('"eva_blast_contact_client_gate"'),
    );
    // O texto sai do renderOpening, nunca do modelo cru.
    expect(processor).toContain("sendText(device, normalizedPhone, sendBodies[index]");
    expect(processor).toContain(
      "const bodies = bolhasVariadas?.length ? bolhasVariadas : [rendered.text]",
    );
  });

  it("a migration nasce com a flag desligada e as funções só para service_role", () => {
    expect(migration).toMatch(/'eva\.disparo_seguro',\s*false/);
    for (const fn of [
      "public.eva_blast_contact_client_gate(uuid, text)",
      "public.eva_blast_lgpd_record(uuid, uuid, uuid)",
      "public.eva_blast_safety_policy(uuid)",
      "public.eva_chip_blast_paused_ids(uuid[])",
      "public.eva_chip_reputation_check(uuid, timestamptz, boolean)",
      "public.eva_chip_reputation_release_expired(timestamptz)",
    ]) {
      expect(migration).toContain(`revoke all on function ${fn} from public, anon, authenticated;`);
      expect(migration).toContain(`grant execute on function ${fn} to service_role;`);
    }
    // Só a Diretoria (autenticada) declara a base legal.
    expect(migration).toContain(
      "grant execute on function public.eva_campaign_set_lgpd(uuid, text, text, text) to authenticated;",
    );
    expect(migration).toContain("private.eva_campaign_is_director(v_campaign.empresa_id, v_actor)");
  });

  it("a pausa só vale para o disparo: OTP e resposta continuam saindo do chip", () => {
    const allows = migration.slice(migration.indexOf("function private.eva_chip_pool_allows"));
    expect(allows).toContain(
      "if p_kind = 'blast' and private.eva_chip_blast_paused(p_device_id, p_at)",
    );
  });

  it("o registro LGPD guarda o hash do destino, nunca o telefone", () => {
    const table = migration.slice(
      migration.indexOf("create table if not exists public.blast_lgpd_register"),
      migration.indexOf("create index if not exists blast_lgpd_register_campaign_idx"),
    );
    expect(table).toContain("destination_hash text not null");
    expect(table).not.toMatch(/\bphone\b/);
    expect(migration).toContain("'legitimate_interest_b2b'");
  });
});
