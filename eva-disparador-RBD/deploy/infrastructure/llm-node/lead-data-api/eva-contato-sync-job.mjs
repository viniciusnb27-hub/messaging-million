/**
 * Job de registro de contato (Frente C). Puxa da EVA os envios novos de e-mail e WhatsApp e grava
 * em eva_base.contato_registro (Cofre). Modo pull: o Cofre não ganha porta pública.
 * DESLIGADO por padrão: só roda com EVA_CONTATO_SYNC_ENABLED=true.
 *
 * Ambiente (arquivo protegido do nó, nunca no git):
 *   EVA_CONTATO_SYNC_ENABLED=true
 *   LEAD_BASE_DSN=postgresql://lead_base_rw:<senha>@yatta-cofre-postgres-1:5432/mega_data
 *   EVA_SUPABASE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co
 *   EVA_SUPABASE_SERVICE_KEY=<service_role>
 * Opcionais: EVA_CONTATO_SYNC_BATCH (500, máx. 2000), EVA_CONTATO_SYNC_MAX_BATCHES (200).
 * Nada de e-mail, telefone ou chave vai para o log.
 */
import { pathToFileURL } from "node:url";
import { createPgPool } from "./postgres-adapter.mjs";

export const ORIGEM = "eva";
export const RPC_PATH = "/rest/v1/rpc/eva_contato_registro_pull";

const log = (event, extra = {}) => console.log(JSON.stringify({ event, ...extra }));

export function normalizeEmail(value) {
  const email = String(value ?? "")
    .trim()
    .toLowerCase();
  return /^[^\s@]+@[^\s@]+$/.test(email) ? email : null;
}

/** 55 + DDD + número, só dígitos. Aceita com ou sem 55; descarta o que não encaixa. */
export function normalizePhone(value) {
  let digits = String(value ?? "").replace(/\D/g, "");
  if (digits.startsWith("0055")) digits = digits.slice(2);
  if (digits.length === 10 || digits.length === 11) digits = `55${digits}`;
  return /^55[0-9]{10,11}$/.test(digits) ? digits : null;
}

/** Linha da RPC -> linha do Cofre, ou null quando a chave não é válida. */
export function mapRow(row) {
  const canal = row?.canal === "email" || row?.canal === "whatsapp" ? row.canal : null;
  if (!canal || !row.origem_id || !row.enviado_em) return null;
  const chave = canal === "email" ? normalizeEmail(row.destino) : normalizePhone(row.destino);
  const enviadoEm = new Date(row.enviado_em);
  if (!chave || Number.isNaN(enviadoEm.getTime())) return null;
  const cnpj = /^[0-9]{14}$/.test(String(row.cnpj ?? "")) ? String(row.cnpj) : null;
  return {
    chave_tipo: canal === "email" ? "email" : "telefone",
    chave,
    cnpj,
    canal,
    campanha: row.campanha ? String(row.campanha).trim().slice(0, 160) || null : null,
    enviado_em: enviadoEm.toISOString(),
    resultado: String(row.resultado ?? "enviado").slice(0, 40),
    origem: ORIGEM,
    origem_id: String(row.origem_id),
  };
}

export const UPSERT_SQL = `
  insert into eva_base.contato_registro
    (chave_tipo, chave, cnpj, canal, campanha, enviado_em, resultado, origem, origem_id)
  select * from unnest(
    $1::text[], $2::text[], $3::text[], $4::text[], $5::text[], $6::timestamptz[],
    $7::text[], $8::text[], $9::text[]
  )
  on conflict (origem, origem_id) do update
    set resultado = excluded.resultado,
        campanha = coalesce(excluded.campanha, eva_base.contato_registro.campanha),
        cnpj = coalesce(excluded.cnpj, eva_base.contato_registro.cnpj)`;

export const CURSOR_GET_SQL =
  "select enviado_em, origem_id from eva_base.contato_sync_cursor where origem = $1";
export const CURSOR_SET_SQL = `
  insert into eva_base.contato_sync_cursor (origem, enviado_em, origem_id, atualizado_em)
  values ($1, $2, $3, now())
  on conflict (origem) do update
    set enviado_em = excluded.enviado_em, origem_id = excluded.origem_id, atualizado_em = now()`;

export function createEvaPuller({ baseUrl, serviceKey, fetchImpl = fetch }) {
  return async function pull({ afterEnviadoEm, afterOrigemId, limit }) {
    const response = await fetchImpl(`${baseUrl.replace(/\/+$/, "")}${RPC_PATH}`, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        p_after_enviado_em: afterEnviadoEm,
        p_after_origem_id: afterOrigemId,
        p_limit: limit,
      }),
      signal: AbortSignal.timeout(30_000),
    });
    if (!response.ok) throw new Error(`eva_pull_http_${response.status}`);
    const rows = await response.json();
    if (!Array.isArray(rows)) throw new Error("eva_pull_invalid_response");
    return rows;
  };
}

/**
 * Puxa lotes até acabar (ou até maxBatches). O cursor só avança depois do lote gravado, na mesma
 * transação: falha no meio repete o lote sem duplicar (upsert por origem_id).
 */
export async function runSync({ pull, pool, batch = 500, maxBatches = 200 }) {
  const stats = { batches: 0, pulled: 0, written: 0, skipped: 0 };
  for (let i = 0; i < maxBatches; i += 1) {
    const cur = (await pool.query(CURSOR_GET_SQL, [ORIGEM])).rows[0];
    const rows = await pull({
      afterEnviadoEm: cur ? new Date(cur.enviado_em).toISOString() : null,
      afterOrigemId: cur ? cur.origem_id : null,
      limit: batch,
    });
    if (rows.length === 0) break;
    stats.batches += 1;
    stats.pulled += rows.length;
    const mapped = rows.map(mapRow).filter(Boolean);
    stats.skipped += rows.length - mapped.length;
    const last = rows[rows.length - 1];
    const client = await pool.connect();
    try {
      await client.query("begin");
      if (mapped.length > 0) {
        const col = (key) => mapped.map((row) => row[key]);
        await client.query(UPSERT_SQL, [
          col("chave_tipo"),
          col("chave"),
          col("cnpj"),
          col("canal"),
          col("campanha"),
          col("enviado_em"),
          col("resultado"),
          col("origem"),
          col("origem_id"),
        ]);
      }
      await client.query(CURSOR_SET_SQL, [
        ORIGEM,
        new Date(last.enviado_em).toISOString(),
        String(last.origem_id),
      ]);
      await client.query("commit");
    } catch (error) {
      await client.query("rollback").catch(() => undefined);
      throw error;
    } finally {
      client.release();
    }
    stats.written += mapped.length;
    if (rows.length < batch) break;
  }
  return stats;
}

function intEnv(name, fallback, max) {
  const value = Number(process.env[name]);
  return Number.isFinite(value) && value > 0 ? Math.min(Math.trunc(value), max) : fallback;
}

async function main() {
  if (process.env.EVA_CONTATO_SYNC_ENABLED !== "true") {
    log("eva_contato_sync_disabled");
    return;
  }
  const { LEAD_BASE_DSN, EVA_SUPABASE_URL, EVA_SUPABASE_SERVICE_KEY } = process.env;
  if (!LEAD_BASE_DSN || !EVA_SUPABASE_URL || !EVA_SUPABASE_SERVICE_KEY) {
    log("eva_contato_sync_config_missing");
    process.exitCode = 1;
    return;
  }
  const pool = await createPgPool(LEAD_BASE_DSN, { max: 2, readOnly: false });
  try {
    const stats = await runSync({
      pull: createEvaPuller({ baseUrl: EVA_SUPABASE_URL, serviceKey: EVA_SUPABASE_SERVICE_KEY }),
      pool,
      batch: intEnv("EVA_CONTATO_SYNC_BATCH", 500, 2000),
      maxBatches: intEnv("EVA_CONTATO_SYNC_MAX_BATCHES", 200, 10_000),
    });
    log("eva_contato_sync_done", stats);
  } catch (error) {
    log("eva_contato_sync_failed", { reason: String(error?.message ?? "error").slice(0, 80) });
    process.exitCode = 1;
  } finally {
    await pool.end?.();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await main();
}
