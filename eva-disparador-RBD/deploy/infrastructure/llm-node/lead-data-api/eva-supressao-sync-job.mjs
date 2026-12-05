/**
 * Sincroniza os opt-outs da EVA para eva_base.supressao (Cofre). Modo pull, roda na VPS.
 * DESLIGADO por padrão: só roda com EVA_SUPRESSAO_SYNC_ENABLED=true.
 *
 * Ambiente (arquivo protegido do nó, nunca no git):
 *   EVA_SUPRESSAO_SYNC_ENABLED=true
 *   EVA_SUPABASE_URL=https://<projeto>.supabase.co
 *   EVA_SUPABASE_SERVICE_ROLE_KEY=...   (só para chamar a RPC eva_cofre_supressoes_since)
 *   LEAD_BASE_DSN=postgresql://lead_base_rw:<senha>@yatta-cofre-postgres-1:5432/mega_data
 * Opcionais: EVA_SUPRESSAO_SYNC_BATCH (1000, máx. 5000), EVA_SUPRESSAO_SYNC_MAX_PAGES (200).
 * Nada de e-mail, telefone ou chave vai para o log: só contagens.
 */
import { createHash } from "node:crypto";
import { fileURLToPath } from "node:url";

export const FONTE = "eva";
const CANAIS = new Set(["email", "whatsapp", "sms", "ligacao", "todos"]);
const log = (event, extra = {}) => console.log(JSON.stringify({ event, ...extra }));

export function sha256Hex(value) {
  return createHash("sha256").update(value, "utf8").digest("hex");
}

/** Mesma regra de supabase/functions/_shared/phone.ts (nono dígito só em móvel). */
export function canonicalPhone(raw) {
  let digits = String(raw ?? "")
    .replace(/@.*$/, "")
    .replace(/\D/g, "");
  if (/^55\d{2}[6-9]\d{7}$/.test(digits)) digits = `${digits.slice(0, 4)}9${digits.slice(4)}`;
  return digits;
}

export function normalizeEmail(raw) {
  const email = String(raw ?? "")
    .trim()
    .toLowerCase();
  return /^[^\s@]+@[^\s@]+$/.test(email) ? email : null;
}

export function normalizeCnpj(raw) {
  const digits = String(raw ?? "").replace(/\D/g, "");
  return digits.length === 14 ? digits : null;
}

/** Linha da RPC -> linha de eva_base.supressao, ou null se inutilizável. */
export function normalizeRow(row) {
  const canal = CANAIS.has(row?.canal) ? row.canal : null;
  const origemRef = String(row?.chave ?? "");
  const criadoEm = row?.ocorrido_em ? new Date(row.ocorrido_em) : null;
  if (!canal || !origemRef || !criadoEm || Number.isNaN(criadoEm.getTime())) return null;
  const email = normalizeEmail(row.email);
  const cnpj = normalizeCnpj(row.cnpj);
  const hash = /^[0-9a-f]{64}$/.test(String(row.destination_hash ?? ""))
    ? row.destination_hash
    : email
      ? sha256Hex(email)
      : null;
  if (!email && !cnpj && !hash) return null;
  return {
    origem: String(row.origem || "eva").slice(0, 40),
    origem_ref: origemRef,
    canal,
    cnpj,
    email,
    telefone: null,
    destination_hash: hash,
    motivo: row.motivo ? String(row.motivo).slice(0, 160) : null,
    criado_em: criadoEm.toISOString(),
  };
}

export const UPSERT_SQL = `
insert into eva_base.supressao
  (origem, origem_ref, canal, cnpj, email, telefone, destination_hash, motivo, criado_em)
select * from unnest($1::text[], $2::text[], $3::text[], $4::text[], $5::text[], $6::text[],
  $7::text[], $8::text[], $9::timestamptz[])
on conflict (origem, origem_ref) do nothing`;

export const CURSOR_SQL = `
insert into eva_base.supressao_cursor (fonte, ultimo_ts, ultima_chave, atualizado_em)
values ($1, $2, $3, now())
on conflict (fonte) do update
  set ultimo_ts = excluded.ultimo_ts, ultima_chave = excluded.ultima_chave, atualizado_em = now()`;

export const READ_CURSOR_SQL =
  "select ultimo_ts, ultima_chave from eva_base.supressao_cursor where fonte = $1";

/** Pull incremental: página por página, cursor gravado na mesma transação das linhas. */
export async function runSync({ pool, fetchPage, batch = 1000, maxPages = 200 }) {
  let inserted = 0;
  let skipped = 0;
  let pages = 0;
  while (pages < maxPages) {
    const client = await pool.connect();
    try {
      const cur = (await client.query(READ_CURSOR_SQL, [FONTE])).rows[0];
      const afterTs = cur ? new Date(cur.ultimo_ts).toISOString() : "-infinity";
      const afterKey = cur?.ultima_chave ?? "";
      const rows = await fetchPage({ afterTs, afterKey, limit: batch });
      if (!rows.length) break;
      const out = [];
      for (const r of rows) {
        const n = normalizeRow(r);
        if (n) out.push(n);
        else skipped += 1;
      }
      await client.query("begin");
      try {
        if (out.length) {
          const col = (k) => out.map((o) => o[k]);
          const res = await client.query(UPSERT_SQL, [
            col("origem"),
            col("origem_ref"),
            col("canal"),
            col("cnpj"),
            col("email"),
            col("telefone"),
            col("destination_hash"),
            col("motivo"),
            col("criado_em"),
          ]);
          inserted += res.rowCount ?? 0;
        }
        const last = rows[rows.length - 1];
        await client.query(CURSOR_SQL, [
          FONTE,
          new Date(last.ocorrido_em).toISOString(),
          last.chave,
        ]);
        await client.query("commit");
      } catch (error) {
        await client.query("rollback").catch(() => undefined);
        throw error;
      }
      pages += 1;
      if (rows.length < batch) break;
    } finally {
      client.release();
    }
  }
  return { inserted, skipped, pages };
}

export function createRpcFetcher({ url, key, fetchImpl = fetch }) {
  return async ({ afterTs, afterKey, limit }) => {
    const res = await fetchImpl(
      `${url.replace(/\/$/, "")}/rest/v1/rpc/eva_cofre_supressoes_since`,
      {
        method: "POST",
        headers: {
          apikey: key,
          authorization: `Bearer ${key}`,
          "content-type": "application/json",
        },
        body: JSON.stringify({ p_after_ts: afterTs, p_after_key: afterKey, p_limit: limit }),
      },
    );
    if (!res.ok) throw new Error(`EVA_RPC_HTTP_${res.status}`);
    const data = await res.json();
    if (!Array.isArray(data)) throw new Error("EVA_RPC_BAD_PAYLOAD");
    return data;
  };
}

async function main() {
  if (process.env.EVA_SUPRESSAO_SYNC_ENABLED !== "true") {
    log("eva_supressao_sync_disabled");
    return;
  }
  const {
    EVA_SUPABASE_URL: url,
    EVA_SUPABASE_SERVICE_ROLE_KEY: key,
    LEAD_BASE_DSN: dsn,
  } = process.env;
  if (!url || !key || !dsn) {
    log("eva_supressao_sync_config_missing");
    process.exitCode = 1;
    return;
  }
  const { createPgPool } = await import("./postgres-adapter.mjs");
  const pool = await createPgPool(dsn, { max: 2, readOnly: false });
  try {
    const batch = Math.min(Number(process.env.EVA_SUPRESSAO_SYNC_BATCH) || 1000, 5000);
    const maxPages = Number(process.env.EVA_SUPRESSAO_SYNC_MAX_PAGES) || 200;
    const result = await runSync({
      pool,
      fetchPage: createRpcFetcher({ url, key }),
      batch,
      maxPages,
    });
    log("eva_supressao_sync_done", result);
  } catch (error) {
    log("eva_supressao_sync_failed", { reason: String(error?.message ?? "error").slice(0, 80) });
    process.exitCode = 1;
  } finally {
    await pool.end().catch(() => undefined);
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) await main();
