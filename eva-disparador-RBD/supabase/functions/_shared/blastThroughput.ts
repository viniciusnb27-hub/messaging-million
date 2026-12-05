// Vazão do disparo para 10 mil mensagens por dia. Puro: sem Deno, sem rede, para o
// blast-processor, os testes e a simulação de carga decidirem igual.
//
// Antes (medido em 26/10):
// - as campanhas rodavam uma depois da outra dentro da chamada; enquanto a primeira
//   esperava o ritmo, as outras não andavam, e a 11ª campanha passava fome (ordem fixa
//   por started_at);
// - cada carga do grupo de chips perguntava o status de TODOS os chips ao provedor, um
//   por vez, a cada chamada (com 70 chips, ~14 s de um orçamento de 20 s);
// - um 429 de um chip encerrava o lote inteiro da campanha;
// - o ritmo mínimo era 5 s por campanha, fixo.
// Agora, tudo por secret da Edge e com o padrão igual ao comportamento antigo:
// - campanhas em paralelo (EVA_BLAST_CAMPAIGN_CONCURRENCY) e em rodízio;
// - status do chip reaproveitado se a última checagem tem menos de
//   EVA_BLAST_POOL_STATUS_FRESH_MS e a carga do grupo roda com concorrência limitada;
// - 429 tira só aquele chip do lote (circuito de 5 min, como antes) e o lote segue até
//   EVA_BLAST_MAX_RATE_LIMITS_PER_RUN 429 na mesma chamada (aí para tudo: é o servidor);
// - ritmo por chip proporcional à saúde: chip com saúde menor espera mais entre envios;
// - meta diária (ver migration 20261031140300): o ritmo espalha o que falta da meta pelo
//   que falta da janela de envio, em vez de gastar a meta de manhã.
// Nenhum destes limites passa por cima da cota diária por chip, da reserva de OTP/respostas,
// do opt-out ou da reserva atômica do banco: eles só dizem quanto trabalho a chamada faz.

export type BlastThroughputConfig = {
  /** Campanhas processadas ao mesmo tempo na chamada (1 = em série, como antes). */
  campaignConcurrency: number;
  /** Piso do ritmo entre dois envios da MESMA campanha, em segundos (antes: 5 fixo). */
  minPaceSeconds: number;
  /** Status do chip com menos de N ms não é perguntado de novo ao provedor (0 = sempre). */
  poolStatusFreshMs: number;
  /** Chips checados ao mesmo tempo na carga do grupo (1 = um por vez, como antes). */
  poolLoadConcurrency: number;
  /** 429 tolerados numa chamada antes de parar tudo (1 = o primeiro para, como antes). */
  maxRateLimitsPerRun: number;
  /** Ritmo por chip proporcional à saúde (false = só o ritmo da campanha, como antes). */
  chipHealthPacing: boolean;
};

export const DEFAULT_THROUGHPUT: BlastThroughputConfig = {
  campaignConcurrency: 1,
  minPaceSeconds: 5,
  poolStatusFreshMs: 0,
  poolLoadConcurrency: 1,
  maxRateLimitsPerRun: 1,
  chipHealthPacing: false,
};

/** Valores recomendados para 10 mil/dia (escala-s2.md). Só documentação e simulação. */
export const RECOMMENDED_THROUGHPUT_10K: BlastThroughputConfig = {
  campaignConcurrency: 4,
  minPaceSeconds: 2,
  poolStatusFreshMs: 60_000,
  poolLoadConcurrency: 8,
  maxRateLimitsPerRun: 3,
  chipHealthPacing: true,
};

function clampInteger(raw: string | undefined, fallback: number, min: number, max: number): number {
  if (raw === undefined || raw === "") return fallback;
  const value = Number(raw);
  if (!Number.isFinite(value)) return fallback;
  return Math.min(max, Math.max(min, Math.floor(value)));
}

export function resolveBlastThroughputConfig(
  env: Record<string, string | undefined> = {},
): BlastThroughputConfig {
  return {
    campaignConcurrency: clampInteger(
      env.EVA_BLAST_CAMPAIGN_CONCURRENCY,
      DEFAULT_THROUGHPUT.campaignConcurrency,
      1,
      8,
    ),
    minPaceSeconds: clampInteger(
      env.EVA_BLAST_MIN_PACE_SECONDS,
      DEFAULT_THROUGHPUT.minPaceSeconds,
      1,
      60,
    ),
    poolStatusFreshMs: clampInteger(
      env.EVA_BLAST_POOL_STATUS_FRESH_MS,
      DEFAULT_THROUGHPUT.poolStatusFreshMs,
      0,
      300_000,
    ),
    poolLoadConcurrency: clampInteger(
      env.EVA_BLAST_POOL_LOAD_CONCURRENCY,
      DEFAULT_THROUGHPUT.poolLoadConcurrency,
      1,
      16,
    ),
    maxRateLimitsPerRun: clampInteger(
      env.EVA_BLAST_MAX_RATE_LIMITS_PER_RUN,
      DEFAULT_THROUGHPUT.maxRateLimitsPerRun,
      1,
      20,
    ),
    chipHealthPacing: env.EVA_BLAST_CHIP_HEALTH_PACING === "true",
  };
}

/**
 * Rodízio das campanhas running: a cada tique a lista começa num ponto diferente, para a
 * 11ª campanha não passar fome atrás das 10 mais antigas. `tick` é qualquer inteiro que
 * muda a cada chamada (ex.: minuto atual).
 */
export function rotateCampaigns<T>(items: readonly T[], tick: number, take: number): T[] {
  if (items.length === 0 || take <= 0) return [];
  const n = items.length;
  const start = ((Math.floor(tick) % n) + n) % n;
  const out: T[] = [];
  for (let i = 0; i < Math.min(take, n); i++) out.push(items[(start + i) % n]);
  return out;
}

/** Roda `fn` sobre os itens com no máximo `limit` ao mesmo tempo, mantendo a ordem. */
export async function mapWithConcurrency<T, R>(
  items: readonly T[],
  limit: number,
  fn: (item: T, index: number) => Promise<R>,
): Promise<R[]> {
  const results = new Array<R>(items.length);
  let next = 0;
  const workers = Array.from({ length: Math.max(1, Math.min(limit, items.length)) }, async () => {
    while (true) {
      const index = next++;
      if (index >= items.length) return;
      results[index] = await fn(items[index], index);
    }
  });
  await Promise.all(workers);
  return results;
}

/** O status guardado do chip ainda vale (não precisa perguntar ao provedor)? */
export function isStatusFresh(
  status: string | null | undefined,
  lastHealthCheckAt: string | null | undefined,
  freshMs: number,
  now: number = Date.now(),
): boolean {
  if (freshMs <= 0 || status !== "connected" || !lastHealthCheckAt) return false;
  const at = new Date(lastHealthCheckAt).getTime();
  return Number.isFinite(at) && now - at >= 0 && now - at < freshMs;
}

/**
 * Espera mínima entre dois envios do MESMO chip. O dono escolhe `interval_seconds` por
 * chip; com saúde 1 o chip respeita esse intervalo; com saúde 0,5 espera o dobro; nunca
 * mais que 4× (saúde abaixo de 0,25 já tem o circuito aberto pela RPC de saúde).
 */
export function chipCooldownMs(intervalSeconds: number, healthScore: number): number {
  const interval = Number.isFinite(intervalSeconds) ? Math.max(5, intervalSeconds) : 45;
  const health = Number.isFinite(healthScore) ? Math.min(1, Math.max(0.25, healthScore)) : 1;
  return Math.round((interval / health) * 1000);
}

/** Chips que ainda estão no intervalo de descanso (enviaram há pouco). */
export function coolingDevices(
  pool: ReadonlyArray<{ id: string; health_score: number }>,
  lastSentAt: ReadonlyMap<string, number>,
  intervalSeconds: number,
  now: number = Date.now(),
): { cooling: Set<string>; earliestReadyAt: number | null } {
  const cooling = new Set<string>();
  let earliestReadyAt: number | null = null;
  for (const device of pool) {
    const last = lastSentAt.get(device.id);
    if (last === undefined) continue;
    const readyAt = last + chipCooldownMs(intervalSeconds, device.health_score);
    if (readyAt > now) {
      cooling.add(device.id);
      if (earliestReadyAt === null || readyAt < earliestReadyAt) earliestReadyAt = readyAt;
    }
  }
  return { cooling, earliestReadyAt };
}

/**
 * Ritmo que espalha o que falta da meta do dia pelo que falta da janela de envio.
 * Sem meta (null) ou meta batida, devolve null (quem decide é o ritmo dos chips ou a
 * negativa da meta).
 */
export function targetPaceSeconds(
  remainingToday: number | null,
  windowSecondsLeft: number | null,
): number | null {
  if (remainingToday === null || windowSecondsLeft === null) return null;
  if (!Number.isFinite(remainingToday) || !Number.isFinite(windowSecondsLeft)) return null;
  if (remainingToday <= 0 || windowSecondsLeft <= 0) return null;
  return windowSecondsLeft / remainingToday;
}

/**
 * Ritmo final de uma campanha: o maior entre o ritmo dos chips (intervalo do dono ÷ chips,
 * com piso configurável) e o ritmo da meta do dia.
 */
export function campaignPaceSeconds(
  intervalSeconds: number,
  connectedChips: number,
  minPaceSeconds: number,
  targetPace: number | null = null,
): number {
  const interval = Number.isFinite(intervalSeconds) ? Math.max(5, intervalSeconds) : 45;
  const chips = Number.isFinite(connectedChips) ? Math.max(1, Math.floor(connectedChips)) : 1;
  const floor = Number.isFinite(minPaceSeconds) ? Math.max(1, minPaceSeconds) : 5;
  const chipPace = Math.max(floor, Math.ceil(interval / chips));
  if (targetPace === null || !Number.isFinite(targetPace)) return chipPace;
  return Math.max(chipPace, Math.ceil(targetPace));
}

/** Uma resposta de RPC significa "a função ainda não existe" (migration não aplicada)? */
export function isMissingRpc(
  error: { code?: string | null; message?: string | null } | null,
): boolean {
  if (!error) return false;
  return (
    error.code === "PGRST202" ||
    error.code === "42883" ||
    /could not find the function/i.test(String(error.message ?? ""))
  );
}

/**
 * Descanso do chip ligado? Sempre que há campanhas em paralelo: sem ele, duas campanhas
 * sorteiam o mesmo chip ao mesmo tempo (no teste de carga, 4 envios simultâneos num chip).
 * Em série (padrão), só com EVA_BLAST_CHIP_HEALTH_PACING, como antes.
 */
export function chipRestEnabled(config: BlastThroughputConfig): boolean {
  return config.chipHealthPacing || config.campaignConcurrency > 1;
}
