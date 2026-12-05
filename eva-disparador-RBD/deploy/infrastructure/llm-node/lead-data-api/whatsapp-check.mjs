/**
 * Validação em lote de WhatsApp da Base de Leads (Cofre), pela checagem da UAZAPI
 * (POST /chat/check): só pergunta se o número tem WhatsApp, NÃO envia mensagem.
 *
 * Documentação da UAZAPI (docs.uazapi.com), conferida em 27/10:
 * - POST /chat/check, header `token`, corpo { numbers: [...] }, devolve uma lista com
 *   { query, jid, isInWhatsapp, verifiedName, error }. Erros: 400 sem números, 401 sem sessão,
 *   500 "WhatsApp client is not connected". Não há limite de lote nem aviso de banimento publicados.
 * - Limite geral: 10 chamadas por segundo por token (rajada de 20); excedeu = 429 com Retry-After.
 * Como o risco real é do lado do WhatsApp (e não está documentado), o ritmo aqui é bem abaixo do
 * limite da API: começa em 50 números por minuto por chip, em lotes de 10, sobe devagar enquanto
 * tudo vai bem e cai ou pausa no primeiro sinal de erro, 429 ou desconexão.
 *
 * Regras:
 * - SÓ chips dedicados à checagem, declarados em arquivo (finalidade "checagem"); nunca os de venda;
 * - cache de 90 dias: o banco nunca devolve para checar quem já foi checado nesse prazo;
 * - nenhum console com dado: telefone e token nunca vão para log;
 * - nenhum LLM.
 */
import { createHash } from "node:crypto";
import {
  cleanName,
  createContactsAdapter,
  normalizeCity,
  pickMobile,
} from "./postgres-adapter.mjs";
import { normalizeMobileBR } from "./base-leads.mjs";

export const DEFAULTS = Object.freeze({
  startPerMin: 50,
  minPerMin: 10,
  maxPerMin: 120,
  maxPerDay: 20_000,
  batchSize: 10,
  raiseEveryCalls: 20,
  raiseFactor: 1.1,
  raiseMinGapMs: 10 * 60_000,
  rateLimitPauseMs: 60_000,
  failurePauseMs: 120_000,
  disconnectedRetryMs: 10 * 60_000,
  maxPauseMs: 30 * 60_000,
  prefillBelow: 500,
  requestTimeoutMs: 15_000,
  offPeak: "22-6",
  scoreBatch: 500,
  reviewBatch: 200,
  maintenancePauseMs: 5_000,
  pilotPauseMs: 3_000,
});

// ------------------------------------------------------------------ chips

const CHIP_ID = /^[A-Za-z0-9_-]{1,40}$/;

/**
 * Confere o arquivo de chips de checagem. Recusa: id inválido, finalidade diferente de "checagem",
 * endereço que não seja https do UAZAPI (ou de um host liberado), token curto, repetido ou
 * igual a um chip de venda (lista de hashes em LEAD_BASE_SALES_TOKEN_SHA256).
 */
export function validateChips(list, env = process.env) {
  if (!Array.isArray(list) || list.length === 0 || list.length > 20)
    throw new Error("check_chips_invalid");
  const allowedHosts = new Set(
    String(env.LEAD_BASE_CHECK_ALLOWED_HOSTS ?? "")
      .split(",")
      .map((v) => v.trim().toLowerCase())
      .filter(Boolean),
  );
  const salesHashes = new Set(
    String(env.LEAD_BASE_SALES_TOKEN_SHA256 ?? "")
      .split(",")
      .map((v) => v.trim().toLowerCase())
      .filter(Boolean),
  );
  const ids = new Set();
  const tokens = new Set();
  return list.map((raw) => {
    const chip = raw && typeof raw === "object" ? raw : {};
    const id = String(chip.id ?? "");
    const token = String(chip.token ?? "");
    if (!CHIP_ID.test(id) || ids.has(id)) throw new Error("check_chips_invalid");
    if (chip.finalidade !== "checagem") throw new Error("check_chip_not_dedicated");
    if (token.length < 8 || tokens.has(token)) throw new Error("check_chips_invalid");
    let url;
    try {
      url = new URL(String(chip.baseUrl ?? ""));
    } catch {
      throw new Error("check_chips_invalid");
    }
    const host = url.hostname.toLowerCase();
    if (
      url.protocol !== "https:" ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      !(host.endsWith(".uazapi.com") || allowedHosts.has(host))
    )
      throw new Error("check_chips_invalid");
    if (salesHashes.has(createHash("sha256").update(token).digest("hex")))
      throw new Error("check_chip_is_sales_chip");
    ids.add(id);
    tokens.add(token);
    return {
      id,
      label: String(chip.label ?? id).slice(0, 60),
      baseUrl: `${url.origin}${url.pathname.replace(/\/+$/, "")}`,
      token,
    };
  });
}

/** Validação local de configuração; não abre banco, nem chama UAZAPI, nem reserva contatos. */
export function simulateCheckConfiguration(value, env = {}) {
  const chips = validateChips(value, env);
  return { chips: chips.length, databaseWrites: 0, providerCalls: 0 };
}

// ------------------------------------------------------------------ ritmo adaptativo

/**
 * Controlador de ritmo de UM chip. Sem relógio próprio: tudo recebe `now` para ser testável.
 * - sobe 10% (mínimo +2) a cada `raiseEveryCalls` lotes seguidos sem erro, no máximo uma vez a
 *   cada 10 minutos, até o teto;
 * - 429: metade do ritmo e pausa (Retry-After ou 1, 2, 4... minutos, o que for maior; teto 30 min);
 * - falha (5xx, tempo esgotado, muitos números com erro): 70% do ritmo e pausa de 2 min por falha seguida;
 * - desconectado: ritmo mínimo e nova tentativa em 10 minutos (só volta se o status estiver conectado).
 */
export function createPacer(options = {}) {
  const cfg = { ...DEFAULTS, ...options };
  const ceiling = Math.max(cfg.minPerMin, cfg.maxPerMin);
  const state = {
    rate: Math.min(ceiling, Math.max(cfg.minPerMin, cfg.startPerMin)),
    okStreak: 0,
    lastRaiseAt: 0,
    rateLimitHits: 0,
    failureStreak: 0,
    pausedUntil: 0,
    status: "ativo",
    lastError: null,
    lastErrorAt: 0,
  };
  const pause = (now, ms) => {
    state.pausedUntil = now + Math.min(ms, cfg.maxPauseMs);
  };
  const markError = (now, code) => {
    state.lastError = code;
    state.lastErrorAt = now;
    state.okStreak = 0;
  };
  return {
    state,
    config: { ...cfg, maxPerMin: ceiling },
    /** Pode chamar agora? Ao fim da pausa volta a "ativo" (exceto desconectado). */
    ready(now) {
      if (state.status === "desconectado") return now >= state.pausedUntil;
      if (state.pausedUntil && now >= state.pausedUntil) {
        state.pausedUntil = 0;
        state.status = "ativo";
      }
      return state.pausedUntil === 0;
    },
    /** Quanto esperar até a próxima chamada, com 20% de variação. */
    delayMs(random = Math.random) {
      const base = (cfg.batchSize / state.rate) * 60_000;
      return Math.round(base * (0.8 + random() * 0.4));
    },
    ok(now) {
      state.status = "ativo";
      state.failureStreak = 0;
      state.okStreak += 1;
      if (
        state.okStreak >= cfg.raiseEveryCalls &&
        now - state.lastRaiseAt >= cfg.raiseMinGapMs &&
        state.rate < ceiling
      ) {
        state.rate = Math.min(
          ceiling,
          Math.max(state.rate + 2, Math.round(state.rate * cfg.raiseFactor)),
        );
        state.okStreak = 0;
        state.lastRaiseAt = now;
        state.rateLimitHits = 0;
      }
    },
    rateLimited(now, retryAfterSeconds) {
      state.status = "pausado";
      state.rateLimitHits += 1;
      state.rate = Math.max(cfg.minPerMin, Math.floor(state.rate / 2));
      markError(now, "limite_429");
      const backoff = cfg.rateLimitPauseMs * 2 ** (state.rateLimitHits - 1);
      pause(now, Math.max(backoff, Math.max(0, Number(retryAfterSeconds) || 0) * 1000));
    },
    failure(now, code = "falha") {
      state.status = "pausado";
      state.failureStreak += 1;
      state.rate = Math.max(cfg.minPerMin, Math.floor(state.rate * 0.7));
      markError(now, code);
      pause(now, cfg.failurePauseMs * state.failureStreak);
    },
    disconnected(now) {
      state.status = "desconectado";
      state.rate = cfg.minPerMin;
      markError(now, "desconectado");
      state.pausedUntil = now + cfg.disconnectedRetryMs;
    },
    /** Status da UAZAPI confirmou "connected": volta a trabalhar. */
    reconnected() {
      state.status = "ativo";
      state.pausedUntil = 0;
    },
  };
}

// ------------------------------------------------------------------ cliente UAZAPI

/**
 * Resultado de /chat/check por número, casando pelo campo `query`. Número sem resposta ou com
 * `error` fica `null` (falha: não se grava como "sem WhatsApp").
 */
export function parseCheckResponse(numbers, body) {
  const byQuery = new Map();
  if (Array.isArray(body)) {
    for (const item of body) {
      if (item && typeof item === "object")
        byQuery.set(String(item.query ?? "").replace(/\D/g, ""), item);
    }
  }
  return numbers.map((number) => {
    const item = byQuery.get(String(number).replace(/\D/g, ""));
    if (!item || item.error || typeof item.isInWhatsapp !== "boolean")
      return { number, active: null };
    return { number, active: item.isInWhatsapp };
  });
}

const DISCONNECTED = /not connected|no active session|disconnected/i;

/** Uma chamada /chat/check. Nunca lança: devolve o tipo do resultado. */
export async function uazapiCheck({ chip, numbers, fetchImpl = fetch, timeoutMs }) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs ?? DEFAULTS.requestTimeoutMs);
  try {
    const response = await fetchImpl(`${chip.baseUrl}/chat/check`, {
      method: "POST",
      redirect: "error",
      headers: { token: chip.token, "content-type": "application/json" },
      body: JSON.stringify({ numbers }),
      signal: controller.signal,
    });
    if (response.status === 429) {
      return {
        kind: "rate_limited",
        retryAfter: Number(response.headers?.get?.("retry-after")) || 0,
      };
    }
    const text = await response.text().catch(() => "");
    if (response.status === 401) return { kind: "disconnected" };
    if (!response.ok) {
      if (DISCONNECTED.test(text)) return { kind: "disconnected" };
      return { kind: "error", code: `http_${response.status}` };
    }
    let body;
    try {
      body = JSON.parse(text);
    } catch {
      return { kind: "error", code: "resposta_invalida" };
    }
    return { kind: "ok", results: parseCheckResponse(numbers, body) };
  } catch {
    return { kind: "error", code: "rede_ou_tempo" };
  } finally {
    clearTimeout(timer);
  }
}

/** GET /instance/status: o chip está conectado? */
export async function uazapiConnected({ chip, fetchImpl = fetch, timeoutMs }) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs ?? DEFAULTS.requestTimeoutMs);
  try {
    const response = await fetchImpl(`${chip.baseUrl}/instance/status`, {
      redirect: "error",
      headers: { token: chip.token },
      signal: controller.signal,
    });
    if (!response.ok) return false;
    const body = await response.json().catch(() => null);
    return body?.instance?.status === "connected";
  } catch {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

// ------------------------------------------------------------------ banco do job

/** Acesso do job ao esquema eva_base. `pool` = usuário de escrita (lead_base_rw). */
export function createCheckStore({ pool }) {
  return {
    async reserve(limit) {
      const out = await pool.query("select id, telefone from eva_base.reservar_para_checar($1)", [
        limit,
      ]);
      return out.rows.map((r) => ({ id: Number(r.id), phone: String(r.telefone) }));
    },
    async record(id, active) {
      if (active === null) {
        await pool.query("select eva_base.registrar_falha($1)", [id]);
        return false;
      }
      const out = await pool.query("select eva_base.registrar_checagem($1,$2) as ok", [id, active]);
      return out.rows?.[0]?.ok === true;
    },
    async release(ids) {
      if (ids.length) await pool.query("select eva_base.liberar_reserva($1::bigint[])", [ids]);
    },
    async backlog() {
      const out = await pool.query(
        `select count(*)::int as n from (select 1 from eva_base.ficha
          where not opt_out and falhas < 3 and situacao_ativa is not false and (whatsapp_checado_em is null
            or whatsapp_checado_em < now() - interval '90 days') limit 100000) q`,
      );
      return Number(out.rows?.[0]?.n) || 0;
    },
    async loadChip(chipId) {
      const out = await pool.query(
        "select checados_hoje, dia::text as dia from eva_base.chip_estado where chip_id = $1",
        [chipId],
      );
      return out.rows?.[0] ?? null;
    },
    async saveChip(chip, pacer, counters, now) {
      const s = pacer.state;
      await pool.query(
        `insert into eva_base.chip_estado (chip_id, rotulo, estado, ritmo_por_min, teto_por_min,
            ok_seguidas, pausado_ate, ultimo_erro, ultimo_erro_em, checados_hoje, dia,
            total_checados, atualizado_em)
         values ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,now())
         on conflict (chip_id) do update set rotulo = excluded.rotulo, estado = excluded.estado,
            ritmo_por_min = excluded.ritmo_por_min, teto_por_min = excluded.teto_por_min,
            ok_seguidas = excluded.ok_seguidas, pausado_ate = excluded.pausado_ate,
            ultimo_erro = coalesce(excluded.ultimo_erro, eva_base.chip_estado.ultimo_erro),
            ultimo_erro_em = coalesce(excluded.ultimo_erro_em, eva_base.chip_estado.ultimo_erro_em),
            checados_hoje = excluded.checados_hoje, dia = excluded.dia,
            total_checados = eva_base.chip_estado.total_checados + $13, atualizado_em = now()`,
        [
          chip.id,
          chip.label,
          s.status,
          s.rate,
          pacer.config.maxPerMin,
          s.okStreak,
          s.pausedUntil ? new Date(s.pausedUntil).toISOString() : null,
          s.lastError,
          s.lastErrorAt ? new Date(s.lastErrorAt).toISOString() : null,
          counters.today,
          counters.day,
          0,
          counters.delta,
        ],
      );
    },
    async stopChip(chip) {
      await pool.query(
        "update eva_base.chip_estado set estado = 'parado', atualizado_em = now() where chip_id = $1",
        [chip.id],
      );
    },
    async getState(key) {
      const out = await pool.query("select valor from eva_base.estado where chave = $1", [key]);
      return out.rows?.[0]?.valor ?? {};
    },
    async setState(key, value) {
      await pool.query(
        `insert into eva_base.estado (chave, valor, atualizado_em) values ($1,$2::jsonb,now())
         on conflict (chave) do update set valor = excluded.valor, atualizado_em = now()`,
        [key, JSON.stringify(value)],
      );
    },
    async updateReceita(u) {
      await pool.query(
        "select eva_base.atualizar_receita($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13)",
        [
          u.cnpj,
          u.ativa,
          u.porte,
          u.abertura,
          u.socios,
          u.nome,
          u.cidade,
          u.uf,
          u.cnae,
          u.emailValido,
          u.nomeFantasia ?? null,
          u.primeiroNome ?? null,
          u.razaoSocial ?? null,
        ],
      );
    },
    async listToReview(limit) {
      const out = await pool.query(
        `select cnpj from eva_base.ficha
          where cnpj is not null
            and (receita_revisada_em is null or receita_revisada_em < now() - interval '90 days')
          order by receita_revisada_em nulls first, id limit $1`,
        [limit],
      );
      return out.rows.map((r) => String(r.cnpj));
    },
    async scoreBatch(product, after, limit) {
      const out = await pool.query(
        "select ultimo, calculadas from eva_base.calcular_lote($1,$2,$3)",
        [product, after, limit],
      );
      return {
        last: Number(out.rows?.[0]?.ultimo) || after,
        count: Number(out.rows?.[0]?.calculadas) || 0,
      };
    },
    async activeProducts() {
      const out = await pool.query(
        "select chave, versao from eva_base.produto where ativo order by chave",
      );
      return out.rows.map((r) => ({ key: String(r.chave), version: Number(r.versao) || 1 }));
    },
    async activePilots() {
      const pilots = (
        await pool.query(
          `select chave, produto, segmentos, meta_por_segmento from eva_base.piloto where ativo order by chave`,
        )
      ).rows;
      const out = [];
      for (const p of pilots) {
        const pracas = (
          await pool.query(
            "select praca, uf, ddds, cidades from eva_base.piloto_praca where piloto = $1 order by praca",
            [p.chave],
          )
        ).rows;
        const segs = (
          await pool.query(
            "select chave, cnaes from eva_base.segmento where produto = $1 and ativo and chave = any($2::text[])",
            [p.produto, p.segmentos],
          )
        ).rows;
        out.push({
          key: String(p.chave),
          product: String(p.produto),
          goal: Number(p.meta_por_segmento),
          pracas: pracas.map((r) => ({
            key: String(r.praca),
            uf: String(r.uf),
            cities: (r.cidades ?? []).map(String),
          })),
          segments: segs.map((r) => ({ key: String(r.chave), cnaes: (r.cnaes ?? []).map(String) })),
        });
      }
      return out;
    },
    async pilotGroupCount(pilot, product, uf, segment) {
      const out = await pool.query(
        `select count(*)::int as n from eva_base.ficha f
          where f.piloto = $1 and f.uf = $2 and eva_base.segmento_de($3, f.cnae) = $4`,
        [pilot, uf, product, segment],
      );
      return Number(out.rows?.[0]?.n) || 0;
    },
    async markPilot(cnpj, pilot) {
      await pool.query("select eva_base.marcar_piloto($1, $2)", [cnpj, pilot]);
    },
    async buildPilot(pilot) {
      const out = await pool.query("select * from eva_base.montar_piloto($1)", [pilot]);
      return out.rows.map((r) => ({
        praca: String(r.praca),
        segmento: String(r.segmento),
        membros: Number(r.membros) || 0,
        meta: Number(r.meta) || 0,
      }));
    },
    async upsertFicha(f) {
      const out = await pool.query(
        "select eva_base.upsert_ficha($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) as r",
        [
          f.telefone,
          f.cnpj,
          f.nome,
          f.cidade,
          f.uf,
          f.cnae,
          f.fonte,
          f.temIfood,
          f.isMei,
          false,
          f.lote,
          f.situacaoAtiva ?? null,
          f.dadosReceita === true,
          f.ifoodBaseEm ?? null,
        ],
      );
      return out.rows?.[0]?.r;
    },
  };
}

// ------------------------------------------------------------------ um passo de um chip

/**
 * Um passo: reserva um lote, pergunta à UAZAPI, grava, ajusta o ritmo. Devolve quanto esperar.
 * `counters` guarda o total do dia deste chip (teto diário).
 */
export async function runChipStep({
  chip,
  pacer,
  store,
  counters,
  fetchImpl = fetch,
  now = Date.now,
  random = Math.random,
}) {
  const t = now();
  const today = new Date(t).toISOString().slice(0, 10);
  if (counters.day !== today) {
    counters.day = today;
    counters.today = 0;
  }
  counters.delta = 0;
  if (!pacer.ready(t)) {
    await store.saveChip(chip, pacer, counters, t);
    return {
      waitMs: Math.max(1_000, Math.min(30_000, pacer.state.pausedUntil - t)),
      outcome: "pausado",
    };
  }
  if (pacer.state.status === "desconectado") {
    const connected = await uazapiConnected({ chip, fetchImpl });
    if (!connected) {
      pacer.disconnected(t);
      await store.saveChip(chip, pacer, counters, t);
      return { waitMs: 60_000, outcome: "desconectado" };
    }
    pacer.reconnected();
  }
  if (counters.today >= pacer.config.maxPerDay) {
    await store.saveChip(chip, pacer, counters, t);
    return { waitMs: 5 * 60_000, outcome: "teto_diario" };
  }
  const room = Math.min(pacer.config.batchSize, pacer.config.maxPerDay - counters.today);
  const batch = await store.reserve(room);
  if (batch.length === 0) {
    await store.saveChip(chip, pacer, counters, t);
    return { waitMs: 30_000, outcome: "sem_fila" };
  }
  const numbers = batch.map((b) => b.phone);
  const result = await uazapiCheck({ chip, numbers, fetchImpl });
  const after = now();
  if (result.kind === "rate_limited") {
    await store.release(batch.map((b) => b.id));
    pacer.rateLimited(after, result.retryAfter);
    await store.saveChip(chip, pacer, counters, after);
    return { waitMs: Math.max(1_000, pacer.state.pausedUntil - after), outcome: "429" };
  }
  if (result.kind === "disconnected") {
    await store.release(batch.map((b) => b.id));
    pacer.disconnected(after);
    await store.saveChip(chip, pacer, counters, after);
    return { waitMs: 60_000, outcome: "desconectado" };
  }
  if (result.kind === "error") {
    await store.release(batch.map((b) => b.id));
    pacer.failure(after, result.code);
    await store.saveChip(chip, pacer, counters, after);
    return { waitMs: Math.max(1_000, pacer.state.pausedUntil - after), outcome: "falha" };
  }
  let saved = 0;
  let missing = 0;
  for (let i = 0; i < batch.length; i += 1) {
    const active = result.results[i]?.active ?? null;
    if (active === null) missing += 1;
    if (await store.record(batch[i].id, active)) saved += 1;
  }
  counters.today += saved;
  counters.delta = saved;
  if (missing / batch.length >= 0.2) pacer.failure(after, "numeros_com_erro");
  else pacer.ok(after);
  await store.saveChip(chip, pacer, counters, after);
  return { waitMs: pacer.ready(after) ? pacer.delayMs(random) : 1_000, outcome: "ok", saved };
}

// ------------------------------------------------------------------ popular as fichas

const IFOOD_SQL = `
select id, name, cnpj_digits, phone, city, state_code,
       coalesce(source_updated_at, source_created_at)::date::text as base_em
from public.leads
where id > $1 and source_deleted_at is null and phone is not null
order by id limit $2`;

/** A Receita é a fonte mais recente: situação, nome, cidade e atividade do CNPJ vêm dela. */
export const RECEITA_BY_CNPJ_SQL = `
select e.cnpj_digits, e.cnpj_basico, e.situacao_cadastral, e.nome_fantasia, e.cnae_fiscal_principal, e.uf,
       m.descricao as cidade, emp.razao_social, emp.porte_empresa,
       e.data_inicio_atividade::text as abertura,
       (select count(*)::int from receita_socios so where so.cnpj_basico = e.cnpj_basico) as socios,
       coalesce(s.opcao_mei = 'S' and s.data_exclusao_mei is null, false) as mei,
       (e.correio_eletronico ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$') as email_valido,
       e.ddd1, e.telefone1, e.ddd2, e.telefone2
from receita_estabelecimentos e
left join receita_empresas emp on emp.cnpj_basico = e.cnpj_basico
left join receita_municipios m on m.codigo = e.municipio
left join receita_simples s on s.cnpj_basico = e.cnpj_basico
where e.cnpj_digits = any($1::text[])`;

/**
 * 1º sócio-administrador PESSOA FÍSICA de cada empresa (qualificação 49, identificador 2): dele sai o primeiro
 * nome dos não-MEI. Sócio PJ ou estrangeiro não entra (viraria "Banco", "Grupo"). Critério de desempate:
 * nome sem palavra de empresa primeiro, depois ordem alfabética (estável). Consulta à parte para que uma coluna
 * diferente na base da Receita derrube só o primeiro nome, não a ficha. Índice: receita_socios (cnpj_basico),
 * em create-ficha-personalizacao.sql.
 */
export const SOCIO_ADMIN_SQL = `
select distinct on (so.cnpj_basico) so.cnpj_basico, so.nome_socio
from receita_socios so
where so.cnpj_basico = any($1::text[]) and so.qualificacao_socio = '49' and so.identificador_socio = '2'
order by so.cnpj_basico,
         (so.nome_socio ~* '\\m(LTDA|EIRELI|S/?A|BANCO|GRUPO|HOLDING|PARTICIPACOES|COMERCIO|EMPRESA|ASSOCIACAO|FUNDO|SERVICOS|INVESTIMENTOS|INDUSTRIA)\\M'),
         so.nome_socio`;

/** Primeiro nome só com letras, com a inicial maiúscula; com dígito ou símbolo, nulo. */
export function firstNameOf(full) {
  const first =
    String(full ?? "")
      .trim()
      .split(/\s+/)[0] ?? "";
  if (!/^[A-Za-zÀ-ÖØ-öø-ÿ]{2,30}$/.test(first)) return null;
  return first.charAt(0).toUpperCase() + first.slice(1).toLowerCase();
}

/**
 * Lê a Receita dos CNPJs e, para os que não são MEI, junta `primeiro_nome` (do 1º sócio-administrador).
 * MEI fica sem sócio: o nome dele vem da razão social, no banco da Eva. Falha na consulta de sócios
 * não derruba a leitura: o primeiro nome fica nulo.
 */
export async function fetchReceita(
  roPool,
  cnpjs,
  warn = (message) =>
    process.stderr.write(`${message}
`),
) {
  const found = await roPool.query(RECEITA_BY_CNPJ_SQL, [cnpjs]);
  const rows = found.rows;
  const basicos = [
    ...new Set(
      rows
        .filter((r) => r.mei !== true && typeof r.cnpj_basico === "string")
        .map((r) => r.cnpj_basico),
    ),
  ];
  const names = new Map();
  if (basicos.length > 0) {
    try {
      const socios = await roPool.query(SOCIO_ADMIN_SQL, [basicos]);
      for (const so of socios.rows ?? []) names.set(String(so.cnpj_basico), so.nome_socio);
    } catch (error) {
      // Sem o primeiro nome; a ficha segue. Avisa uma vez por lote (coluna ou índice faltando na Receita).
      warn(`socios_admin_indisponivel: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
  for (const r of rows)
    r.primeiro_nome = r.mei === true ? null : firstNameOf(names.get(String(r.cnpj_basico)));
  return { ...found, rows };
}

/** Porte da ficha: MEI primeiro; depois o código da Receita (01 micro, 03 pequeno, 05 demais). */
export function mapPorte(isMei, code) {
  if (isMei) return "mei";
  if (code === "01") return "me";
  if (code === "03") return "epp";
  if (code == null || code === "" || code === "00") return null;
  return "demais";
}

/** Argumentos de eva_base.atualizar_receita a partir de uma linha da Receita (ou da ausência dela). */
export function receitaUpdate(cnpj, receita) {
  if (!receita) {
    // CNPJ que a Receita não conhece mais: baixa. Sai da fila (a faixa cai para P3).
    return {
      cnpj,
      ativa: false,
      porte: null,
      abertura: null,
      socios: null,
      nome: null,
      nomeFantasia: null,
      razaoSocial: null,
      primeiroNome: null,
      cidade: null,
      uf: null,
      cnae: null,
      emailValido: false,
    };
  }
  return {
    cnpj,
    ativa: receita.situacao_cadastral === "02",
    porte: mapPorte(receita.mei === true, receita.porte_empresa),
    abertura:
      receita.abertura && /^\d{4}-\d{2}-\d{2}$/.test(receita.abertura) ? receita.abertura : null,
    socios: Number.isFinite(Number(receita.socios)) ? Number(receita.socios) : null,
    nome: cleanName(receita.nome_fantasia, receita.razao_social) || null,
    nomeFantasia: cleanName(receita.nome_fantasia, "") || null,
    razaoSocial: cleanName("", receita.razao_social) || null,
    primeiroNome: receita.mei === true ? null : firstNameOf(receita.primeiro_nome),
    cidade: receita.cidade ? normalizeCity(receita.cidade) : null,
    uf: receita.uf ? String(receita.uf).toUpperCase() : null,
    cnae: receita.cnae_fiscal_principal ? String(receita.cnae_fiscal_principal) : null,
    emailValido: receita.email_valido === true,
  };
}

/**
 * Ficha de um estabelecimento do iFood. A base do iFood tem cerca de 2 anos: o iFood vira só uma
 * marca ("teve iFood" e a data da base). Com CNPJ ATIVO na Receita, os dados são os da Receita;
 * sem correspondência ativa, a ficha entra marcada como inativa (não é checada e cai para P3).
 */
export function ifoodFicha(row, receita) {
  const active = receita?.situacao_cadastral === "02";
  const base = {
    cnpj: row.cnpj_digits,
    fonte: "ifood",
    temIfood: true,
    ifoodBaseEm: row.base_em ?? null,
    lote: "ifood",
  };
  if (active) {
    const telefone = normalizeMobileBR(row.phone) ?? pickMobile(receita);
    if (!telefone) return null;
    return {
      ...base,
      telefone,
      nome: cleanName(receita.nome_fantasia, receita.razao_social) || String(row.name ?? ""),
      cidade: normalizeCity(receita.cidade),
      uf: String(receita.uf ?? "").toUpperCase(),
      cnae: String(receita.cnae_fiscal_principal ?? ""),
      isMei: receita.mei === true,
      situacaoAtiva: true,
      dadosReceita: true,
    };
  }
  const telefone = normalizeMobileBR(row.phone);
  if (!telefone) return null;
  return {
    ...base,
    telefone,
    nome: String(row.name ?? ""),
    cidade: normalizeCity(row.city),
    uf: String(row.state_code ?? "").toUpperCase(),
    cnae: "",
    isMei: false,
    situacaoAtiva: false,
    dadosReceita: false,
  };
}

/**
 * Traz mais fichas das fontes, só quando a fila de checagem está curta: primeiro a base do iFood
 * (cruzada com a Receita pelo CNPJ), depois os MEIs da Receita (em ordem de CNPJ). O cursor de cada
 * fonte fica no banco. `roPool` é o usuário somente leitura da fonte. Devolve quantas fichas novas
 * entraram.
 */
export async function populateFromSources({ store, roPool, pageSize = 200, lote = "fonte" }) {
  const state = await store.getState("popular");
  let inserted = 0;
  if (!state.ifood_done) {
    const rows = (await roPool.query(IFOOD_SQL, [Number(state.ifood_cursor) || 0, pageSize])).rows;
    const receita = new Map();
    if (rows.length > 0) {
      const found = await fetchReceita(
        roPool,
        rows.map((r) => String(r.cnpj_digits)),
      );
      for (const r of found.rows) receita.set(String(r.cnpj_digits), r);
    }
    for (const row of rows) {
      const rec = receita.get(String(row.cnpj_digits));
      const ficha = ifoodFicha(row, rec);
      if (!ficha) continue;
      if ((await store.upsertFicha(ficha)) === "inserida") inserted += 1;
      // A Receita vence: porte, abertura e sócios entram já na primeira vez, para a nota sair certa.
      if (rec) await store.updateReceita(receitaUpdate(String(row.cnpj_digits), rec));
    }
    if (rows.length > 0) state.ifood_cursor = Number(rows[rows.length - 1].id);
    if (rows.length < pageSize) state.ifood_done = true;
    await store.setState("popular", state);
    return { inserted, source: "ifood", done: false };
  }
  if (!state.mei_done) {
    const adapter = createContactsAdapter({ pool: roPool });
    const page = await adapter.contacts({
      filters: {},
      limit: pageSize,
      cursor: state.mei_cursor ?? null,
    });
    const detail = new Map();
    if (page.rows.length > 0) {
      const found = await fetchReceita(
        roPool,
        page.rows.map((r) => String(r.cnpj)),
      );
      for (const r of found.rows) detail.set(String(r.cnpj_digits), r);
    }
    for (const row of page.rows) {
      const r = await store.upsertFicha({
        telefone: row.phone,
        cnpj: row.cnpj,
        nome: row.name,
        cidade: row.city,
        uf: row.uf,
        cnae: row.cnae,
        fonte: "receita",
        temIfood: false,
        isMei: true,
        situacaoAtiva: true,
        dadosReceita: true,
        lote,
      });
      if (r === "inserida") inserted += 1;
      const rec = detail.get(String(row.cnpj));
      if (rec) await store.updateReceita(receitaUpdate(String(row.cnpj), rec));
    }
    state.mei_cursor = page.nextCursor;
    if (!page.nextCursor) state.mei_done = true;
    await store.setState("popular", state);
    return { inserted, source: "receita", done: state.mei_done === true };
  }
  return { inserted: 0, source: null, done: true };
}

// ------------------------------------------------------------------ piloto por praça

/**
 * Todas as combinações de busca de um piloto: praça x segmento x prefixo de CNAE x cidade (capital e
 * região metropolitana). Cada uma é lida da Receita em páginas, com cursor guardado no banco.
 */
export function pilotCombos(pilot) {
  const combos = [];
  for (const praca of pilot.pracas)
    for (const segment of pilot.segments)
      for (const cnae of segment.cnaes)
        for (const city of praca.cities)
          combos.push({
            id: `${pilot.key}:${praca.key}:${segment.key}:${cnae}:${city}`,
            praca: praca.key,
            uf: praca.uf,
            segment: segment.key,
            cnae,
            city,
          });
  return combos;
}

/**
 * Traz UMA página de MEIs ativos da Receita para o piloto: só a praça e os segmentos dele (não a base
 * do Brasil inteira). Pára de buscar um grupo quando ele já tem o dobro da meta (nem todo número tem
 * WhatsApp nem nota mínima). Marca as fichas como alvo do piloto: a checagem de WhatsApp atende elas
 * primeiro. Devolve se ainda há o que buscar.
 */
export async function populatePilotPage({ store, roPool, pageSize = 200 }) {
  const state = await store.getState("popular_piloto");
  const cursors = state.cursors ?? {};
  for (const pilot of await store.activePilots()) {
    const counts = new Map();
    for (const combo of pilotCombos(pilot)) {
      const done = cursors[combo.id];
      if (done === "done") continue;
      const groupKey = `${combo.praca}:${combo.segment}`;
      if (!counts.has(groupKey))
        counts.set(
          groupKey,
          await store.pilotGroupCount(pilot.key, pilot.product, combo.uf, combo.segment),
        );
      if (counts.get(groupKey) >= pilot.goal * 2) continue;
      const adapter = createContactsAdapter({ pool: roPool });
      const page = await adapter.contacts({
        filters: { uf: combo.uf, city: combo.city, cnae: combo.cnae },
        limit: pageSize,
        cursor: typeof done === "string" ? done : null,
      });
      const detail = new Map();
      if (page.rows.length > 0) {
        const found = await fetchReceita(
          roPool,
          page.rows.map((r) => String(r.cnpj)),
        );
        for (const r of found.rows) detail.set(String(r.cnpj_digits), r);
      }
      let inserted = 0;
      for (const row of page.rows) {
        const r = await store.upsertFicha({
          telefone: row.phone,
          cnpj: row.cnpj,
          nome: row.name,
          cidade: row.city,
          uf: row.uf,
          cnae: row.cnae,
          fonte: "receita",
          temIfood: false,
          isMei: true,
          situacaoAtiva: true,
          dadosReceita: true,
          lote: "piloto",
        });
        if (r === "inserida") inserted += 1;
        const rec = detail.get(String(row.cnpj));
        if (rec) await store.updateReceita(receitaUpdate(String(row.cnpj), rec));
        await store.markPilot(String(row.cnpj), pilot.key);
      }
      cursors[combo.id] = page.nextCursor ?? "done";
      await store.setState("popular_piloto", { cursors });
      return { inserted, more: true, combo: combo.id };
    }
  }
  return { inserted: 0, more: false, combo: null };
}

/** Completa a fila de cada piloto ativo com quem já tem WhatsApp confirmado e a nota mínima. */
export async function buildPilots({ store }) {
  const out = [];
  for (const pilot of await store.activePilots())
    out.push({ pilot: pilot.key, groups: await store.buildPilot(pilot.key) });
  return out;
}

// ------------------------------------------------------------------ manutenção fora do pico

/**
 * Horário de menor movimento, em Brasília. A janela vem como "22-6" (das 22h às 6h; vale virar a
 * meia-noite) e a nota de afinidade e a revisão na Receita só andam dentro dela.
 */
export function inOffPeak(nowMs, window = "22-6") {
  const m = /^(\d{1,2})-(\d{1,2})$/.exec(String(window));
  if (!m) return false;
  const start = Number(m[1]);
  const end = Number(m[2]);
  if (start > 23 || end > 24) return false;
  const hour = Number(
    new Intl.DateTimeFormat("en-GB", {
      hour: "2-digit",
      hourCycle: "h23",
      timeZone: "America/Sao_Paulo",
    }).format(new Date(nowMs)),
  );
  return start <= end ? hour >= start && hour < end : hour >= start || hour < end;
}

/**
 * Um passo de nota de afinidade: um lote pequeno a partir do cursor guardado no banco. Se os pesos
 * mudaram (versão nova) ou passou uma semana, recomeça do início, sempre aos poucos. Nunca se calcula a
 * base inteira de uma vez. Devolve quantas notas saíram (0 = nada a fazer agora).
 */
export async function scoreStep({ store, now = Date.now, batch = 500 }) {
  let done = 0;
  for (const product of await store.activeProducts()) {
    const key = `afinidade_${product.key}`;
    const state = await store.getState(key);
    let cursor = Number(state.cursor) || 0;
    const weekAgo = now() - 7 * 24 * 60 * 60_000;
    if (
      state.version !== product.version ||
      !state.startedAt ||
      Date.parse(state.startedAt) < weekAgo
    ) {
      cursor = 0;
      state.startedAt = new Date(now()).toISOString();
    }
    const out = await store.scoreBatch(product.key, cursor, batch);
    await store.setState(key, {
      cursor: out.count > 0 ? out.last : cursor,
      version: product.version,
      startedAt: state.startedAt,
      // Chegou ao fim: guarda o cursor no fim até a semana virar ou os pesos mudarem.
      finishedAt: out.count === 0 ? new Date(now()).toISOString() : null,
    });
    done += out.count;
  }
  return done;
}

/**
 * Um passo da revisão na Receita: confere um lote pequeno de CNPJs (os nunca revisados primeiro, depois
 * os de mais de 90 dias). Baixa na Receita tira o contato da fila. Devolve quantas fichas revisou.
 */
export async function reviewStep({ store, roPool, batch = 200 }) {
  const cnpjs = await store.listToReview(batch);
  if (cnpjs.length === 0) return 0;
  const found = await fetchReceita(roPool, cnpjs);
  const byCnpj = new Map(found.rows.map((r) => [String(r.cnpj_digits), r]));
  for (const cnpj of cnpjs) await store.updateReceita(receitaUpdate(cnpj, byCnpj.get(cnpj)));
  return cnpjs.length;
}

// ------------------------------------------------------------------ o job

/**
 * Liga o job: um laço por chip (ritmo próprio), um laço que popula as fichas quando a fila
 * está curta e um batimento a cada 30 s (o painel mostra "ligado" por ele).
 * `signal` (AbortSignal) encerra tudo com calma.
 */
export async function runJob({
  chips,
  store,
  roPool,
  options = {},
  fetchImpl = fetch,
  now = Date.now,
  sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
  random = Math.random,
  signal,
}) {
  const stopped = () => signal?.aborted === true;
  const loops = chips.map(async (chip) => {
    const pacer = createPacer(options);
    const saved = await store.loadChip(chip.id).catch(() => null);
    const today = new Date(now()).toISOString().slice(0, 10);
    const counters = {
      day: today,
      today: saved?.dia === today ? Number(saved.checados_hoje) || 0 : 0,
      delta: 0,
    };
    while (!stopped()) {
      let waitMs = 30_000;
      try {
        waitMs = (await runChipStep({ chip, pacer, store, counters, fetchImpl, now, random }))
          .waitMs;
      } catch {
        pacer.failure(now(), "erro_interno");
        waitMs = 60_000;
      }
      await sleep(waitMs);
    }
    await store.stopChip(chip).catch(() => undefined);
  });
  const populate = async () => {
    while (!stopped()) {
      let waitMs = 60_000;
      try {
        if (roPool && (await store.backlog()) < (options.prefillBelow ?? DEFAULTS.prefillBelow)) {
          const out = await populateFromSources({ store, roPool });
          waitMs = out.source ? 2_000 : 10 * 60_000;
        }
      } catch {
        waitMs = 60_000;
      }
      await sleep(waitMs);
    }
  };
  const heartbeat = async () => {
    while (!stopped()) {
      await store
        .setState("job_batimento", { chips: chips.length, at: new Date(now()).toISOString() })
        .catch(() => undefined);
      await sleep(30_000);
    }
  };
  // Nota de afinidade e revisão na Receita: lotes pequenos, só fora do horário de pico, com pausa.
  const maintenance = async () => {
    const window = options.offPeak ?? DEFAULTS.offPeak;
    while (!stopped()) {
      let waitMs = 5 * 60_000;
      try {
        if (inOffPeak(now(), window)) {
          const scored = await scoreStep({
            store,
            now,
            batch: options.scoreBatch ?? DEFAULTS.scoreBatch,
          });
          const reviewed = roPool
            ? await reviewStep({
                store,
                roPool,
                batch: options.reviewBatch ?? DEFAULTS.reviewBatch,
              })
            : 0;
          waitMs =
            scored + reviewed > 0
              ? (options.maintenancePauseMs ?? DEFAULTS.maintenancePauseMs)
              : 15 * 60_000;
        }
      } catch {
        waitMs = 5 * 60_000;
      }
      await sleep(waitMs);
    }
  };
  // Piloto por praça: busca poucas páginas por vez, com pausa, e completa a fila a cada 5 minutos.
  const pilot = async () => {
    let lastBuild = 0;
    while (!stopped()) {
      let waitMs = 10 * 60_000;
      try {
        if (roPool) {
          const out = await populatePilotPage({ store, roPool });
          waitMs = out.more ? (options.pilotPauseMs ?? DEFAULTS.pilotPauseMs) : 10 * 60_000;
        }
        if (now() - lastBuild >= 5 * 60_000) {
          await buildPilots({ store });
          lastBuild = now();
        }
      } catch {
        waitMs = 60_000;
      }
      await sleep(waitMs);
    }
  };
  await Promise.all([...loops, populate(), heartbeat(), maintenance(), pilot()]);
}
