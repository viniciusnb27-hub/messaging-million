import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  containsLink,
  findLibraryMatch,
  isGenericVoiceText,
  maxCharsForSeconds,
  normalizeVoiceText,
  parseElevenLabsVoices,
  parseVoiceEconomySettings,
  parseVoiceLibraryItems,
  personalizedRemainder,
  spokenPart,
  voiceSimilarity,
  voiceTextKey,
} from "../../supabase/functions/_shared/voice-economy.ts";
// @ts-expect-error módulo .mjs sem tipos
import { parseArgs, planRender } from "../../scripts/voice/render-voice-library.mjs";

const read = (path: string) => readFileSync(path, "utf8");

const LIBRARY = parseVoiceLibraryItems([
  {
    id: "a",
    text: "Tem sim! A sua primeira consulta é grátis. Você faz o cadastro no portal, usa a consulta e depois decide se quer contratar um plano.",
    path: "MOBIMEDICAL/gratis_primeira_consulta/x.ogg",
  },
  {
    id: "b",
    text: "O pagamento é feito somente pelo portal do paciente, de forma segura. Eu nunca peço pagamento, senha ou código aqui pelo WhatsApp.",
    path: "MOBIMEDICAL/preco_forma_pagamento/y.ogg",
  },
  { id: "sem-caminho", text: "x" },
]);

describe("voz econômica: casamento com a biblioteca", () => {
  it("ignora linhas inválidas da lista pronta", () => {
    expect(LIBRARY.map((i) => i.id)).toEqual(["a", "b"]);
    expect(parseVoiceLibraryItems(null)).toEqual([]);
  });

  it("normaliza acento, caixa e pontuação", () => {
    expect(normalizeVoiceText("  Olá, Você!  ")).toBe("ola voce");
  });

  it("casa uma resposta quase igual à da biblioteca", () => {
    const match = findLibraryMatch(
      "Tem sim: a sua primeira consulta é grátis! Você faz o cadastro no portal, usa a consulta e depois decide se quer contratar um plano.",
      LIBRARY,
      0.8,
    );
    expect(match?.item.id).toBe("a");
    expect(match?.score).toBeGreaterThan(0.9);
  });

  it("não casa uma resposta de outro assunto", () => {
    expect(
      findLibraryMatch("O plano familiar cobre até quatro pessoas na mesma casa.", LIBRARY, 0.8),
    ).toBeNull();
    expect(voiceSimilarity("", "oi")).toBe(0);
  });

  it("manda em texto só a frase com link, número ou e-mail", () => {
    const reply =
      "Tem sim! A sua primeira consulta é grátis. Você faz o cadastro no portal, usa a consulta e depois decide se quer contratar um plano. Acesse https://portal.exemplo/abc para começar.";
    expect(personalizedRemainder(reply)).toBe("Acesse https://portal.exemplo/abc para começar.");
    expect(spokenPart(reply)).not.toContain("https");
    expect(findLibraryMatch(reply, LIBRARY, 0.8)?.item.id).toBe("a");
    expect(personalizedRemainder("Sem dado nenhum aqui.")).toBe("");
  });

  it("só aceita como candidato texto genérico", () => {
    expect(isGenericVoiceText("Funcionamos vinte e quatro horas por dia.")).toBe(true);
    expect(isGenericVoiceText("Seu código é 123456.")).toBe(false);
    expect(isGenericVoiceText("Veja em https://x.com")).toBe(false);
    expect(isGenericVoiceText("Fale com a gente: a@b.com")).toBe(false);
    expect(isGenericVoiceText("a".repeat(241))).toBe(false);
    expect(containsLink("veja www.exemplo.com")).toBe(true);
  });

  it("a chave de repetição ignora acento, caixa e pontuação", async () => {
    expect(await voiceTextKey("Olá, tudo bem?")).toBe(await voiceTextKey("ola tudo bem"));
    expect(await voiceTextKey("Olá")).toMatch(/^[0-9a-f]{64}$/);
  });

  it("limita o texto pelos segundos máximos", () => {
    expect(maxCharsForSeconds(30)).toBe(420);
    expect(maxCharsForSeconds(20)).toBe(280);
  });

  it("lê os ajustes com padrões seguros", () => {
    expect(parseVoiceEconomySettings(null)).toMatchObject({
      maxNewAudiosPerDay: 50,
      newAudioEveryNMessages: 3,
      maxSeconds: 30,
      voiceChosen: false,
    });
    expect(
      parseVoiceEconomySettings({ maxNewAudiosPerDay: 7, voiceChosen: true, voiceId: "v" }),
    ).toMatchObject({ maxNewAudiosPerDay: 7, voiceChosen: true, voiceId: "v" });
  });
});

describe("voz econômica: vozes da conta", () => {
  it("põe as vozes em português primeiro e ignora lixo", () => {
    const voices = parseElevenLabsVoices({
      voices: [
        { voice_id: "ingles-123", name: "Adam", labels: { language: "en" } },
        { voice_id: "portugues-1", name: "Camila", labels: { language: "pt", gender: "female" } },
        { voice_id: "verificada-1", name: "Bia", verified_languages: [{ language: "pt-BR" }] },
        { name: "sem id" },
        null,
      ],
    });
    expect(voices.map((v) => v.voiceId)).toEqual(["verificada-1", "portugues-1", "ingles-123"]);
    expect(voices.filter((v) => v.isPortuguese)).toHaveLength(2);
    expect(parseElevenLabsVoices({})).toEqual([]);
  });
});

describe("voz econômica: comando de geração", () => {
  it("respeita o teto de itens e de caracteres", () => {
    const queue = [
      { id: "1", approved_text: "a".repeat(100) },
      { id: "2", approved_text: "b".repeat(100) },
      { id: "3", approved_text: "c".repeat(100) },
    ];
    expect(planRender(queue, { maxItems: 2, maxChars: 1000 }).selected).toHaveLength(2);
    const byChars = planRender(queue, { maxItems: 10, maxChars: 250 });
    expect(byChars.selected.map((i: { id: string }) => i.id)).toEqual(["1", "2"]);
    expect(byChars.skipped).toHaveLength(1);
    expect(byChars.chars).toBe(200);
  });

  it("exige a empresa e valida os tetos", () => {
    expect(() => parseArgs([])).toThrow();
    const id = "e9100000-0000-4000-8000-000000000010";
    expect(parseArgs(["--empresa-id", id])).toMatchObject({ apply: false, maxItems: 80 });
    expect(parseArgs(["--empresa-id", id, "--apply"]).apply).toBe(true);
    expect(() => parseArgs(["--empresa-id", id, "--max-items", "0"])).toThrow();
  });

  it("o script não imprime segredo e só gera com --apply", () => {
    const script = read("scripts/voice/render-voice-library.mjs");
    expect(script).toContain("if (!args.apply)");
    expect(script).toContain("voiceChosen");
    expect(script).not.toMatch(/console\.(log|error)\([^)]*(serviceKey|elevenKey)/);
  });
});

describe("voz econômica: contratos de código e banco", () => {
  const migration = read("supabase/migrations/20261028530000_eva_voice_economy.sql");
  const seed = read("supabase/migrations/20261028530100_eva_voice_library_50_seed.sql");
  const processMessage = read("supabase/functions/process-message/index.ts");
  const render = read("supabase/functions/eva-voice-library-render/index.ts");

  it("seed com 62 respostas genéricas e sem áudio gerado", () => {
    const rows = seed.match(/^ {2}\('[a-z0-9_]+', '/gm) ?? [];
    expect(rows).toHaveLength(62);
    expect(seed).not.toMatch(/https?:\/\//);
    expect(seed).toContain("'voz-economica-2026-10-28'");
    expect(seed).not.toMatch(/voice_status\s*=\s*'ready'/);
  });

  it("voz Roberta com Eleven v4 como padrão, aceita só os modelos conhecidos", () => {
    const roberta = read("supabase/migrations/20261028530200_eva_voice_roberta_eleven_v4.sql");
    expect(roberta).toContain("RGymW84CSmfVugnA5tvA");
    expect(roberta).toContain("p_model_id not in ('eleven_flash_v2_5', 'eleven_v4')");
    expect(roberta).not.toMatch(/enableds*=s*true/);
    const tts = read("supabase/functions/_shared/elevenlabs-tts.ts");
    expect(tts).toContain('ELEVENLABS_TTS_MODEL_V4 = "eleven_v4"');
    expect(tts).toContain("!ELEVENLABS_TTS_MODELS.includes(modelId)");
  });

  it("tetos com os padrões pedidos e RLS nas tabelas novas", () => {
    expect(migration).toContain("max_new_audios_per_day integer not null default 50");
    expect(migration).toContain("new_audio_every_n_messages integer not null default 3");
    expect(migration).toContain("max_seconds integer not null default 30");
    expect((migration.match(/enable row level security/g) ?? []).length).toBe(4);
    expect(migration).toContain("eva_voice_cost_report");
    expect(migration).toContain("voice_chosen_at");
  });

  it("process-message: voz só após áudio, biblioteca antes de gerar, teto antes do TTS", () => {
    const start = processMessage.indexOf("const sendAutomaticReply = async");
    const body = processMessage.slice(start, start + 9000);
    expect(body.indexOf("!incomingWasAudio")).toBeGreaterThan(-1);
    expect(body.indexOf("findLibraryMatch")).toBeLessThan(body.indexOf("eva_voice_economy_gate"));
    expect(body.indexOf("eva_voice_economy_gate")).toBeLessThan(
      body.indexOf("generateSpeechWithElevenLabs"),
    );
    expect(body).toContain("personalizedRemainder");
    expect(body).toContain('recordVoiceOutcome("library"');
    expect(body).toContain('recordVoiceOutcome("generated"');
    expect(body).toContain("eva_voice_library_promote_generated");
    expect(body).toContain("return await sendAutomaticText(number, text)");
  });

  it("Edge de voz: amostra em cache, lista de vozes e geração bloqueada sem voz escolhida", () => {
    expect(render).toContain('"list_voices"');
    expect(render).toContain("_samples/");
    expect(render).toContain("voice_not_chosen");
    expect(render).toContain("eva_service_is_c_level_owner");
    expect(render).not.toMatch(/console\.log\([^)]*API_KEY/);
  });
});
