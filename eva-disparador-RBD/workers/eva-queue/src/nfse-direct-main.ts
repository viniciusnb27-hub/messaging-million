/**
 * Entrada do serviço de NFS-e direto no Emissor Nacional (sem intermediária).
 *
 * Liga o runner (`nfse-direct-runner.ts`) ao provedor (`nfse/emissor-nacional-provider.ts`)
 * e roda um tick a cada `EVA_NFSE_DIRECT_INTERVAL_MS` (padrão 5 minutos, mínimo 1 minuto).
 *
 * Desligado por padrão: sem `EVA_NFSE_DIRECT_ENABLED=true` o tick não faz nada, e a flag de
 * banco `eva.nfse_emission` da empresa também precisa estar ligada. O certificado A1 vem do
 * Vault a cada tick, fica só em memória e nunca é logado.
 *
 * Roda no Bun: o HTTP do provedor usa `fetch` com `tls` (no Bun o undici ignora certificado).
 */
import { createClient } from "@supabase/supabase-js";
import { createEmissorNacionalProvider, loadA1FromPfx } from "./nfse/emissor-nacional-provider";
import { runNfseDirectTick } from "./nfse-direct-runner";

const DEFAULT_INTERVAL_MS = 5 * 60_000;
const MIN_INTERVAL_MS = 60_000;

function required(name: string): string {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Falta a variável de ambiente ${name}.`);
  return value;
}

function intervalMs(): number {
  const raw = Number(process.env.EVA_NFSE_DIRECT_INTERVAL_MS);
  if (!Number.isFinite(raw) || raw <= 0) return DEFAULT_INTERVAL_MS;
  return Math.max(MIN_INTERVAL_MS, Math.trunc(raw));
}

const db = createClient(required("SUPABASE_URL"), required("SUPABASE_SERVICE_ROLE_KEY"), {
  auth: { persistSession: false, autoRefreshToken: false },
});

const controller = new AbortController();
for (const signal of ["SIGINT", "SIGTERM"] as const) {
  process.on(signal, () => controller.abort());
}

const sleep = (ms: number) =>
  new Promise<void>((resolve) => {
    const timer = setTimeout(resolve, ms);
    controller.signal.addEventListener(
      "abort",
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
  });

const every = intervalMs();
console.log(
  JSON.stringify({
    event: "eva_nfse_direct_started",
    enabled: process.env.EVA_NFSE_DIRECT_ENABLED === "true",
    intervalMs: every,
    releaseSha: process.env.EVA_RELEASE_SHA ?? "unknown",
  }),
);

while (!controller.signal.aborted) {
  try {
    const receipt = await runNfseDirectTick({
      db: db as unknown as Parameters<typeof runNfseDirectTick>[0]["db"],
      env: (name) => process.env[name],
      createProvider: ({ ambiente, certificate, emitente }) =>
        createEmissorNacionalProvider({ ambiente, certificate, emitente }),
      loadA1: loadA1FromPfx,
    });
    if (receipt.enabled) {
      console.log(JSON.stringify({ event: "eva_nfse_direct_tick", ...receipt }));
    }
  } catch (error) {
    console.error(
      JSON.stringify({
        event: "eva_nfse_direct_error",
        error: error instanceof Error ? error.name : "unknown_error",
      }),
    );
  }
  await sleep(every);
}

console.log(JSON.stringify({ event: "eva_nfse_direct_stopped" }));
