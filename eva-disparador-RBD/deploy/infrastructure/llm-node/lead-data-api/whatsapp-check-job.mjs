/**
 * Entrada do job de validação de WhatsApp da Base de Leads. DESLIGADO por padrão: só roda com
 * LEAD_BASE_CHECK_ENABLED=true. Sem a chave ele sai na hora, sem tocar em banco nem em chip.
 *
 * Ambiente (arquivo protegido do nó, nunca no git):
 *   LEAD_BASE_CHECK_ENABLED=true
 *   LEAD_BASE_DSN=postgresql://lead_base_rw:<senha>@yatta-cofre-postgres-1:5432/mega_data
 *   LEAD_DATA_SOURCE_DSN=postgresql://lead_data_api_ro:<senha>@yatta-cofre-postgres-1:5432/mega_data
 *   LEAD_BASE_CHECK_CHIPS_FILE=/etc/eva/lead-base-check-chips.json   (chmod 600)
 * Opcionais: LEAD_BASE_CHECK_START_PER_MIN (50), LEAD_BASE_CHECK_MAX_PER_MIN (120),
 *   LEAD_BASE_CHECK_MAX_PER_DAY (20000), LEAD_BASE_CHECK_BATCH (10),
 *   LEAD_BASE_CHECK_ALLOWED_HOSTS, LEAD_BASE_SALES_TOKEN_SHA256,
 *   LEAD_BASE_OFF_PEAK ("22-6"), LEAD_BASE_SCORE_BATCH (500), LEAD_BASE_REVIEW_BATCH (200).
 * Arquivo de chips: [{ "id": "checagem-1", "label": "Chip de checagem 1", "finalidade": "checagem",
 *   "baseUrl": "https://<servidor>.uazapi.com", "token": "<token da instância>" }]
 * Nada de dado pessoal, telefone ou token vai para o log.
 */
import { readFileSync } from "node:fs";
import { createPgPool } from "./postgres-adapter.mjs";
import {
  createCheckStore,
  runJob,
  simulateCheckConfiguration,
  validateChips,
} from "./whatsapp-check.mjs";

const log = (event, extra = {}) => console.log(JSON.stringify({ event, ...extra }));

function intEnv(name, fallback) {
  const value = Number(process.env[name]);
  return Number.isFinite(value) && value > 0 ? Math.trunc(value) : fallback;
}

async function main() {
  if (process.argv.includes("--simulate")) {
    const file = process.env.LEAD_BASE_CHECK_CHIPS_FILE || "";
    try {
      const raw = JSON.parse(readFileSync(file, "utf8"));
      const summary = simulateCheckConfiguration(raw, process.env);
      log("lead_base_check_simulation_valid", summary);
    } catch (error) {
      log("lead_base_check_simulation_invalid", { reason: String(error?.message ?? "invalid") });
      process.exitCode = 1;
    }
    return;
  }
  if (process.env.LEAD_BASE_CHECK_ENABLED !== "true") {
    log("lead_base_check_disabled");
    return;
  }
  const file = process.env.LEAD_BASE_CHECK_CHIPS_FILE || "";
  let chips;
  try {
    chips = validateChips(JSON.parse(readFileSync(file, "utf8")), process.env);
  } catch (error) {
    log("lead_base_check_chips_invalid", { reason: String(error?.message ?? "invalid") });
    process.exitCode = 1;
    return;
  }
  if (!process.env.LEAD_BASE_DSN) {
    log("lead_base_check_dsn_missing");
    process.exitCode = 1;
    return;
  }
  const rwPool = await createPgPool(process.env.LEAD_BASE_DSN, { max: 4, readOnly: false });
  const roPool = process.env.LEAD_DATA_SOURCE_DSN
    ? await createPgPool(process.env.LEAD_DATA_SOURCE_DSN, { max: 2 })
    : null;
  const controller = new AbortController();
  for (const signal of ["SIGTERM", "SIGINT"]) process.on(signal, () => controller.abort());
  log("lead_base_check_started", { chips: chips.length });
  await runJob({
    chips,
    store: createCheckStore({ pool: rwPool }),
    roPool,
    options: {
      startPerMin: intEnv("LEAD_BASE_CHECK_START_PER_MIN", 50),
      maxPerMin: intEnv("LEAD_BASE_CHECK_MAX_PER_MIN", 120),
      maxPerDay: intEnv("LEAD_BASE_CHECK_MAX_PER_DAY", 20_000),
      batchSize: Math.min(intEnv("LEAD_BASE_CHECK_BATCH", 10), 50),
      // Nota de afinidade e revisão na Receita: lotes pequenos, só nesta janela (horário de Brasília).
      offPeak: process.env.LEAD_BASE_OFF_PEAK || "22-6",
      scoreBatch: Math.min(intEnv("LEAD_BASE_SCORE_BATCH", 500), 2000),
      reviewBatch: Math.min(intEnv("LEAD_BASE_REVIEW_BATCH", 200), 1000),
    },
    signal: controller.signal,
  });
  await rwPool.end?.();
  await roPool?.end?.();
  log("lead_base_check_stopped");
}

main().catch(() => {
  log("lead_base_check_crashed");
  process.exitCode = 1;
});
