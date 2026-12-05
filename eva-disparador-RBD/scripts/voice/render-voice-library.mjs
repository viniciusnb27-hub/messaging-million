#!/usr/bin/env node
// Gera UMA vez o áudio das respostas aprovadas da biblioteca de voz e guarda no storage privado
// (eva-voice-library), com o hash do texto no caminho. Roda só com --apply; sem ele é simulação.
// Teto de itens e de caracteres; recusa se a voz ainda não foi escolhida no cartão ElevenLabs.
//
//   SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... ELEVENLABS_API_KEY=... \
//   node scripts/voice/render-voice-library.mjs --empresa-id <uuid> [--max-items 80] [--max-chars 15000] [--apply]
//
// Nunca imprime chave, texto de cliente ou áudio. Só contagens e códigos das respostas.
import { createHash } from "node:crypto";
import { pathToFileURL } from "node:url";

export const DEFAULT_MAX_ITEMS = 80;
export const DEFAULT_MAX_CHARS = 15000;
const DEFAULT_MODEL = "eleven_v4";
const FORMAT = "opus_48000_64";
const MAX_AUDIO_BYTES = 2 * 1024 * 1024;

/** Escolhe da fila o que cabe nos tetos, na ordem recebida. */
export function planRender(
  queue,
  { maxItems = DEFAULT_MAX_ITEMS, maxChars = DEFAULT_MAX_CHARS } = {},
) {
  const selected = [];
  const skipped = [];
  let chars = 0;
  for (const item of queue) {
    const length = String(item.approved_text ?? "").length;
    if (selected.length >= maxItems || chars + length > maxChars) {
      skipped.push(item);
      continue;
    }
    selected.push(item);
    chars += length;
  }
  return { selected, skipped, chars };
}

export function parseArgs(argv) {
  const out = {
    apply: false,
    maxItems: DEFAULT_MAX_ITEMS,
    maxChars: DEFAULT_MAX_CHARS,
    empresaId: null,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--apply") out.apply = true;
    else if (arg === "--empresa-id") out.empresaId = argv[++i] ?? null;
    else if (arg === "--max-items") out.maxItems = Number(argv[++i]);
    else if (arg === "--max-chars") out.maxChars = Number(argv[++i]);
    else throw new Error(`argumento desconhecido: ${arg}`);
  }
  if (!out.empresaId || !/^[0-9a-f-]{36}$/i.test(out.empresaId))
    throw new Error("informe --empresa-id <uuid>");
  if (!Number.isInteger(out.maxItems) || out.maxItems < 1 || out.maxItems > 200)
    throw new Error("--max-items deve ficar entre 1 e 200");
  if (!Number.isInteger(out.maxChars) || out.maxChars < 100 || out.maxChars > 100000)
    throw new Error("--max-chars deve ficar entre 100 e 100000");
  return out;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const base = (process.env.SUPABASE_URL ?? "").replace(/\/$/, "");
  const serviceKey = process.env.SUPABASE_SERVICE_ROLE_KEY ?? "";
  const elevenKey = process.env.ELEVENLABS_API_KEY ?? "";
  if (!base || !serviceKey) throw new Error("faltam SUPABASE_URL e SUPABASE_SERVICE_ROLE_KEY");
  if (args.apply && !elevenKey) throw new Error("falta ELEVENLABS_API_KEY");

  const headers = {
    apikey: serviceKey,
    Authorization: `Bearer ${serviceKey}`,
    "Content-Type": "application/json",
  };
  const rpc = async (name, body) => {
    const response = await fetch(`${base}/rest/v1/rpc/${name}`, {
      method: "POST",
      headers,
      body: JSON.stringify(body),
    });
    if (!response.ok) throw new Error(`rpc ${name} falhou (${response.status})`);
    return response.json();
  };

  const settings = await rpc("eva_voice_economy_settings_read", { p_empresa_id: args.empresaId });
  if (!settings.voiceChosen || !settings.voiceId)
    throw new Error("a voz ainda não foi escolhida no cartão ElevenLabs: nada a fazer");

  const model = settings.modelId || DEFAULT_MODEL;
  const queue = await rpc("eva_voice_library_render_queue", { p_limit: 200 });
  const plan = planRender(queue, args);
  console.log(
    `fila: ${queue.length} | a gerar: ${plan.selected.length} | fora do teto: ${plan.skipped.length} | caracteres: ${plan.chars}`,
  );
  if (!args.apply) {
    console.log("simulação: nada foi gerado. Rode de novo com --apply para gerar.");
    return;
  }

  let rendered = 0;
  let failed = 0;
  for (const item of plan.selected) {
    const objectPath = `${item.product_code}/${item.intent_code}/${item.content_sha256}.ogg`;
    try {
      const url = new URL(
        `https://api.elevenlabs.io/v1/text-to-speech/${encodeURIComponent(settings.voiceId)}`,
      );
      url.searchParams.set("output_format", FORMAT);
      const response = await fetch(url, {
        method: "POST",
        headers: { "Content-Type": "application/json", "xi-api-key": elevenKey },
        body: JSON.stringify({ text: item.approved_text, model_id: model }),
        signal: AbortSignal.timeout(30_000),
      });
      if (!response.ok) throw new Error("provider_rejected");
      const bytes = new Uint8Array(await response.arrayBuffer());
      if (bytes.byteLength === 0 || bytes.byteLength > MAX_AUDIO_BYTES)
        throw new Error("audio_invalid");
      const upload = await fetch(`${base}/storage/v1/object/eva-voice-library/${objectPath}`, {
        method: "POST",
        headers: {
          apikey: serviceKey,
          Authorization: `Bearer ${serviceKey}`,
          "Content-Type": "audio/ogg",
          "x-upsert": "true",
        },
        body: bytes,
      });
      if (!upload.ok) throw new Error("storage_upload_failed");
      await rpc("eva_voice_library_record_render", {
        p_item_id: item.id,
        p_status: "ready",
        p_voice_id: settings.voiceId,
        p_voice_model: model,
        p_audio_object_path: objectPath,
        p_audio_sha256: createHash("sha256").update(bytes).digest("hex"),
        p_audio_byte_length: bytes.byteLength,
        p_generated_by: null,
      });
      rendered += 1;
    } catch (error) {
      failed += 1;
      const code = error instanceof Error ? error.message.slice(0, 80) : "unknown";
      await rpc("eva_voice_library_record_render", {
        p_item_id: item.id,
        p_status: "failed",
        p_failure_code: code,
      }).catch(() => undefined);
      console.log(`falhou: ${item.intent_code} (${code})`);
    }
  }
  console.log(`gerados: ${rendered} | falhas: ${failed} | caracteres enviados: ${plan.chars}`);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch((error) => {
    console.error(error instanceof Error ? error.message : "erro");
    process.exit(1);
  });
}
