/**
 * Base de Leads organizada (Cofre): ficha única por telefone/CNPJ, faixas P1/P2/P3, fila diária,
 * importador de bases novas e números do painel. Fala só com o esquema `eva_base` (create-base-schema.sql).
 *
 * Regras:
 * - SQL fixo, tudo por parâmetro; nenhum texto de quem chama entra no SQL;
 * - nenhum console: dado pessoal nunca vai para log;
 * - telefone só sai pela operação `contacts` (fila), para o servidor da Eva (HMAC);
 * - SÓ entra na fila quem tem WhatsApp confirmado há no máximo 90 dias, fora de opt-out e sem
 *   disparo nos últimos 90 dias. Só faixas P1 e P2.
 * - nenhum LLM.
 */
import { VALID_DDDS, cleanName, normalizeCity } from "./postgres-adapter.mjs";

export const CACHE_DAYS = 90;
export const QUEUE_PAGE_MAX = 200;
export const IMPORT_BATCH_MAX = 200;
export const FAIXA_LABEL = Object.freeze({ 1: "P1", 2: "P2", 3: "P3" });
const DDD_SET = new Set(VALID_DDDS);

export class BaseRequestError extends Error {
  constructor(code = "invalid_request") {
    super(code);
    this.name = "BaseRequestError";
    this.code = code;
  }
}

/**
 * Celular canônico (55 + DDD + 9 + 8 dígitos) a partir de qualquer formato, ou null.
 * Aceita "(41) 99999-9999", "+55 41 99999-9999", "041999999999" e a forma antiga sem o nono dígito
 * ("(41) 8888-7777", celular que começa em 6 a 9). Fixo, sem DDD e número repetido saem.
 */
export function normalizeMobileBR(raw) {
  let d = String(raw ?? "").replace(/\D/g, "");
  if (d.length > 13) return null;
  if (d.startsWith("0") && d.length >= 11) d = d.replace(/^0+/, "");
  if ((d.length === 12 || d.length === 13) && d.startsWith("55")) d = d.slice(2);
  let local = null;
  const ddd = d.slice(0, 2);
  const number = d.slice(2);
  if (!DDD_SET.has(ddd)) return null;
  if (/^9[0-9]{8}$/.test(number)) local = number;
  else if (/^[6-9][0-9]{7}$/.test(number)) local = `9${number}`;
  if (!local || /^(\d)\1+$/.test(local)) return null;
  return `55${ddd}${local}`;
}

/** Faixa da ficha. Espelha a coluna gerada `eva_base.ficha.faixa`. */
export function computeFaixa({ temIfood, isMei, whatsappAtivo, optOut, situacaoAtiva = null }) {
  if (optOut) return 3;
  // iFood só vale com o CNPJ ATIVO na Receita (a base do iFood é antiga); sem correspondência, P3.
  if (whatsappAtivo === true && temIfood && situacaoAtiva === true) return 1;
  if (whatsappAtivo === true && (situacaoAtiva === true || (isMei && situacaoAtiva !== false)))
    return 2;
  return 3;
}

const yes = (value) => /^(1|s|sim|y|yes|true|verdadeiro|x)$/i.test(String(value ?? "").trim());

/**
 * Valida e normaliza as linhas de uma importação (já mapeadas pelo navegador:
 * telefone, cnpj, nome, cidade, uf, cnae, ifood, mei, optout). Dedup por telefone e por CNPJ
 * dentro do arquivo. Devolve as linhas boas e a contagem de cada motivo de rejeição.
 */
export function prepareImportRows(rows, { seenPhones = new Set(), seenCnpjs = new Set() } = {}) {
  if (!Array.isArray(rows) || rows.length > IMPORT_BATCH_MAX) throw new BaseRequestError();
  const valid = [];
  const rejected = {};
  const bump = (reason) => {
    rejected[reason] = (rejected[reason] ?? 0) + 1;
  };
  for (const row of rows) {
    if (!row || typeof row !== "object" || Array.isArray(row)) {
      bump("linha_invalida");
      continue;
    }
    const phone = normalizeMobileBR(row.telefone);
    if (!phone) {
      bump("celular_invalido");
      continue;
    }
    const cnpjDigits = String(row.cnpj ?? "").replace(/\D/g, "");
    const cnpj = /^[0-9]{14}$/.test(cnpjDigits) ? cnpjDigits : null;
    if (seenPhones.has(phone) || (cnpj && seenCnpjs.has(cnpj))) {
      bump("repetido_no_arquivo");
      continue;
    }
    seenPhones.add(phone);
    if (cnpj) seenCnpjs.add(cnpj);
    const uf = String(row.uf ?? "")
      .trim()
      .toUpperCase();
    valid.push({
      telefone: phone,
      cnpj,
      nome: cleanName(String(row.nome ?? ""), "").slice(0, 120),
      cidade: normalizeCity(row.cidade).slice(0, 80),
      uf: /^[A-Z]{2}$/.test(uf) ? uf : "",
      cnae: String(row.cnae ?? "")
        .replace(/\D/g, "")
        .slice(0, 7),
      temIfood: yes(row.ifood),
      isMei: yes(row.mei),
      optOut: yes(row.optout),
    });
  }
  return { valid, rejected };
}

/** Lote de uma planilha: letras, números e traço. */
export function cleanBatchName(value) {
  const name = String(value ?? "")
    .trim()
    .replace(/[^A-Za-z0-9 _.-]/g, "")
    .slice(0, 80);
  return name || "planilha";
}

export const DEFAULT_PRODUCT = "mobimedical";

/** Chave de produto (minúsculas, números e _). Sem produto, o MobiMedical. */
export function parseProduct(value) {
  if (value == null || value === "") return DEFAULT_PRODUCT;
  const key = String(value).trim().toLowerCase();
  if (!/^[a-z0-9_]{2,30}$/.test(key)) throw new BaseRequestError();
  return key;
}

/** Valida o pedido de fila (`contacts`). Só aceita WhatsApp confirmado. */
export function parseQueueRequest(payload) {
  const filters = payload?.filters ?? {};
  // CHECK_ON_SEND (adendo 09/11): ficha ainda sem checagem; o chip da campanha confere no envio.
  // Só junto com o segmento da campanha.
  const phoneMode = String(filters.phone ?? "").toUpperCase();
  if (phoneMode !== "WHATSAPP_CONFIRMED" && phoneMode !== "CHECK_ON_SEND")
    throw new BaseRequestError("whatsapp_confirmation_required");
  const onSend = phoneMode === "CHECK_ON_SEND";
  if (onSend && !["mei", "b2b", "restaurante"].includes(String(filters.segmento ?? "")))
    throw new BaseRequestError("segment_required_for_check_on_send");
  if (filters.source != null && !["RECEITA", "ALL"].includes(String(filters.source).toUpperCase()))
    throw new BaseRequestError();
  if (filters.activeOnly != null && filters.activeOnly !== true) throw new BaseRequestError();
  const uf =
    filters.uf == null || filters.uf === "" ? null : String(filters.uf).trim().toUpperCase();
  if (uf !== null && !/^[A-Z]{2}$/.test(uf)) throw new BaseRequestError();
  let city = null;
  if (filters.city != null && String(filters.city).trim() !== "") {
    city = normalizeCity(filters.city);
    if (city.length < 2 || city.length > 80 || !/^[A-Z0-9' -]+$/.test(city))
      throw new BaseRequestError();
    if (uf === null) throw new BaseRequestError("uf_required_for_city");
  }
  let cnaeLo = null;
  let cnaeHi = null;
  if (filters.cnae != null && String(filters.cnae).trim() !== "") {
    const digits = String(filters.cnae).replace(/\D/g, "");
    if (digits.length < 2 || digits.length > 7) throw new BaseRequestError();
    cnaeLo = digits.padEnd(7, "0");
    cnaeHi = digits.padEnd(7, "9");
  }
  const limit = Math.max(1, Math.min(Math.trunc(Number(payload?.limit)) || 1, QUEUE_PAGE_MAX));
  const product = parseProduct(filters.product);
  let pilot = null;
  if (filters.pilot != null && filters.pilot !== "") {
    pilot = String(filters.pilot).trim().toLowerCase();
    if (!/^[a-z0-9_]{2,40}$/.test(pilot)) throw new BaseRequestError();
  }
  // Cursor: faixa.balde.ordem.id (balde = nota / 10). A ordem do banco é faixa, balde decrescente,
  // vez na cidade e id; o -1000 inicial fica antes de qualquer balde.
  let after = [0, -1000, 0, 0];
  let cursor = null;
  if (payload?.cursor != null && payload.cursor !== "") {
    const m = /^([12])\.([0-9]{1,2})\.([0-9]{1,9})\.([0-9]{1,18})$/.exec(String(payload.cursor));
    if (!m) throw new BaseRequestError();
    after = [Number(m[1]), -Number(m[2]), Number(m[3]), Number(m[4])];
    cursor = String(payload.cursor);
  }
  let personType = null;
  if (filters.personType != null && filters.personType !== "") {
    personType = String(filters.personType).trim().toLowerCase();
    if (personType !== "mei" && personType !== "empresa") throw new BaseRequestError();
  }
  // Filtro iFood (segmentos da campanha): true = só quem tem iFood, false = só quem não tem.
  let ifood = null;
  if (filters.ifood != null && filters.ifood !== "") {
    if (filters.ifood === true || String(filters.ifood).toLowerCase() === "true") ifood = true;
    else if (filters.ifood === false || String(filters.ifood).toLowerCase() === "false")
      ifood = false;
    else throw new BaseRequestError();
  }
  return {
    uf,
    city,
    cnaeLo,
    cnaeHi,
    limit,
    after,
    cursor,
    product,
    pilot,
    personType,
    ifood,
    onSend,
  };
}

/**
 * Fila diária. $1 faixa, $2 -balde, $3 ordem, $4 id (cursor), $5 UF, $6 cidade, $7/$8 CNAE,
 * $9 produto, $10 limite, $11 piloto (ou nulo), $12 tipo de pessoa (mei, empresa ou nulo), $13 iFood (true, false ou nulo).
 * Produto com so_ifood (Cardápio Digital) só recebe quem tem iFood: é o WhatsApp da loja.
 * Ordem: P1 antes de P2; depois a PRIORIDADE (nota de afinidade do produto + bônus da posição do
 * segmento na ordem de venda, de 10 em 10 pontos, maior primeiro); dentro do mesmo grupo, a "ordem" é a
 * vez da ficha na sua cidade (uma por cidade por rodada), então as cidades se alternam. Se o produto tem
 * DDD ou cidades alvo configurados, só entram essas regiões (para casar com os anúncios da mesma região);
 * com piloto, só a fila montada do piloto. Só ficha já pontuada, só WhatsApp confirmado nos últimos 90
 * dias, fora de opt-out e do funil Público/Licitação (guardado, fora do disparo automático), com CNPJ
 * (a campanha exige), com nota maior que zero (nota 0 = CNAE de clínica ou holding: não dispara) e sem
 * disparo nos últimos 90 dias.
 */
export const QUEUE_SQL = `
select f.id, f.faixa, f.ordem, (a.prioridade / 10)::int as balde, a.nota::int as nota,
       a.prioridade::int as prioridade, a.segmento, fp.praca,
       f.cnpj, f.nome, f.telefone, f.cidade, f.uf, f.cnae, f.fonte, f.tipo_pessoa, f.tem_ifood,
       f.nome_fantasia, f.razao_social, f.porte, f.primeiro_nome
from eva_base.ficha f
join eva_base.afinidade a on a.ficha_id = f.id and a.produto = $9
join eva_base.produto pr on pr.chave = $9
left join eva_base.fila_piloto fp on fp.ficha_id = f.id and fp.piloto = $11
where f.whatsapp_ativo is true
  and f.whatsapp_checado_em > now() - interval '${CACHE_DAYS} days'
  and not f.opt_out
  and f.funil is null
  and a.nota > 0
  and f.faixa in (1, 2)
  and f.cnpj is not null
  and f.ordem is not null
  and (f.ultimo_disparo_em is null or f.ultimo_disparo_em < now() - interval '${CACHE_DAYS} days')
  and (f.faixa, -(a.prioridade / 10), f.ordem, f.id) > ($1::smallint, $2::integer, $3::integer, $4::bigint)
  and ($5::text is null or f.uf = $5)
  and ($6::text is null or f.cidade = $6)
  and ($7::text is null or (f.cnae >= $7 and f.cnae <= $8))
  and ($11::text is null or fp.ficha_id is not null)
  and ($12::text is null or f.tipo_pessoa = $12)
  and ($13::boolean is null or f.tem_ifood = $13)
  and (not pr.so_ifood or f.tem_ifood)
  and (not exists (select 1 from eva_base.fila_alvo t0 where t0.produto = $9)
       or exists (select 1 from eva_base.fila_alvo t
                   where t.produto = $9
                     and ((t.tipo = 'ddd' and t.chave = f.ddd)
                       or (t.tipo = 'cidade' and t.uf = f.uf and t.chave = f.cidade))))
order by f.faixa, -(a.prioridade / 10), f.ordem, f.id
limit $10`;

/**
 * Fila para checar no envio (CHECK_ON_SEND). Mesmos filtros, sem exigir WhatsApp confirmado: só
 * ficha ativa na Receita, fora de opt-out e de quem já se sabe sem WhatsApp (whatsapp_ativo = false),
 * pontuada, com CNPJ e sem disparo recente. Ordem: prioridade e id (a ficha sem checagem ainda não
 * tem faixa nem vez na cidade). Cursor: $2 = -balde, $4 = id.
 */
export const QUEUE_ON_SEND_SQL = `
select f.id, f.faixa, 0 as ordem, (a.prioridade / 10)::int as balde, a.nota::int as nota,
       a.prioridade::int as prioridade, a.segmento, fp.praca,
       (f.whatsapp_ativo is true and f.whatsapp_checado_em > now() - interval '${CACHE_DAYS} days') as wa_ok,
       f.cnpj, f.nome, f.telefone, f.cidade, f.uf, f.cnae, f.fonte, f.tipo_pessoa, f.tem_ifood,
       f.nome_fantasia, f.razao_social, f.porte, f.primeiro_nome
from eva_base.ficha f
join eva_base.afinidade a on a.ficha_id = f.id and a.produto = $9
join eva_base.produto pr on pr.chave = $9
left join eva_base.fila_piloto fp on fp.ficha_id = f.id and fp.piloto = $11
where f.whatsapp_ativo is not false
  and f.situacao_ativa is true
  and not f.opt_out
  and f.funil is null
  and a.nota > 0
  and f.cnpj is not null
  and (f.ultimo_disparo_em is null or f.ultimo_disparo_em < now() - interval '${CACHE_DAYS} days')
  and (-(a.prioridade / 10), f.id) > ($2::integer, $4::bigint)
  and ($5::text is null or f.uf = $5)
  and ($6::text is null or f.cidade = $6)
  and ($7::text is null or (f.cnae >= $7 and f.cnae <= $8))
  and ($11::text is null or fp.ficha_id is not null)
  and ($12::text is null or f.tipo_pessoa = $12)
  and ($13::boolean is null or f.tem_ifood = $13)
  and (not pr.so_ifood or f.tem_ifood)
  and (not exists (select 1 from eva_base.fila_alvo t0 where t0.produto = $9)
       or exists (select 1 from eva_base.fila_alvo t
                   where t.produto = $9
                     and ((t.tipo = 'ddd' and t.chave = f.ddd)
                       or (t.tipo = 'cidade' and t.uf = f.uf and t.chave = f.cidade))))
order by -(a.prioridade / 10), f.id
limit $10`;

export const PRODUCT_SQL =
  "select chave, nome, canal, ativo, versao from eva_base.produto order by chave";

export const STATS_SQL = `
select fonte, faixa::int as faixa,
       count(*)::int as total,
       count(*) filter (where whatsapp_checado_em is not null)::int as validados,
       count(*) filter (where whatsapp_ativo is true)::int as validos,
       count(*) filter (where disparos > 0)::int as disparados
from eva_base.ficha group by fonte, faixa order by fonte, faixa`;

export const CHIPS_SQL = `
select chip_id, rotulo, estado, ritmo_por_min, teto_por_min, pausado_ate, ultimo_erro,
       ultimo_erro_em, checados_hoje, total_checados, atualizado_em
from eva_base.chip_estado order by chip_id`;

export const QUEUE_BACKLOG_SQL = `
select count(*)::int as n from eva_base.ficha
where not opt_out and falhas < 3 and situacao_ativa is not false
  and (whatsapp_checado_em is null or whatsapp_checado_em < now() - interval '${CACHE_DAYS} days')`;

const UPSERT_SQL = `select eva_base.upsert_ficha($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14) as r`;

function toQueueContact(row, onSend = false) {
  return {
    cnpj: String(row.cnpj),
    name: cleanName(row.nome, ""),
    phone: String(row.telefone),
    city: String(row.cidade ?? "").slice(0, 80),
    uf: String(row.uf ?? "").slice(0, 2),
    cnae: String(row.cnae ?? "").slice(0, 7),
    faixa: FAIXA_LABEL[Number(row.faixa)] ?? "P3",
    fonte: String(row.fonte),
    personType: row.tipo_pessoa === "mei" ? "mei" : "empresa",
    hasIfood: row.tem_ifood === true,
    nomeFantasia: row.nome_fantasia ? String(row.nome_fantasia).slice(0, 120) : null,
    razaoSocial: row.razao_social ? String(row.razao_social).slice(0, 150) : null,
    porte: row.porte ? String(row.porte) : null,
    primeiroNome: row.primeiro_nome ? String(row.primeiro_nome) : null,
    affinity: Number(row.nota) || 0,
    priority: Number(row.prioridade) || 0,
    segment: row.segmento ? String(row.segmento) : "",
    praca: row.praca ? String(row.praca) : "",
    whatsappConfirmed: onSend ? row.wa_ok === true : true,
  };
}

async function inReadOnlyTx(pool, fn) {
  const client = await pool.connect();
  try {
    await client.query("begin read only");
    try {
      await client.query("set local statement_timeout = 6000");
      return await fn(client);
    } finally {
      await client.query("rollback").catch(() => undefined);
    }
  } finally {
    client.release();
  }
}

// ------------------------------------------------------------------ afinidade: regras e alvos

export const RULE_TYPES = Object.freeze([
  "base",
  "email",
  "cnae",
  "cnae_b2b",
  "porte",
  "abertura",
  "abertura_b2b",
  "socios",
  "ifood",
  "ifood_b2b",
  "regiao",
  "regiao_b2b",
]);
const RULE_KEYS = Object.freeze({
  porte: ["mei", "me", "epp", "demais"],
  abertura: ["ate_1", "1_3", "3_5", "5_10", "mais_10"],
  abertura_b2b: ["ate_1", "1_3", "3_5", "5_10", "mais_10"],
  socios: ["1", "2", "3_mais"],
  ifood: ["sim"],
  ifood_b2b: ["sim"],
  base: ["base"],
  email: ["mei", "b2b"],
});
export const MAX_RULES = 200;
export const MAX_TARGETS = 50;

/**
 * Regras de afinidade vindas da tela: tipo, chave e peso (-100 a 100). A nota do contato é a base
 * mais os pesos que casam (CNAE pelo prefixo mais longo; porte; tempo de abertura; sócios; marca iFood
 * com CNPJ ativo; região por UF ou DDD), limitada a 0-100.
 */
export function parseRules(value) {
  if (!Array.isArray(value) || value.length > MAX_RULES)
    throw new BaseRequestError("invalid_rules");
  const seen = new Set();
  return value.map((raw) => {
    const type = String(raw?.type ?? "");
    let key = String(raw?.key ?? "").trim();
    const weight = Number(raw?.weight);
    if (!RULE_TYPES.includes(type) || !Number.isInteger(weight) || weight < -100 || weight > 100)
      throw new BaseRequestError("invalid_rules");
    if (type === "cnae" || type === "cnae_b2b") key = key.replace(/\D/g, "");
    if (type === "regiao" || type === "regiao_b2b") key = key.toUpperCase();
    const ok =
      type === "cnae" || type === "cnae_b2b"
        ? /^[0-9]{2,7}$/.test(key)
        : type === "regiao" || type === "regiao_b2b"
          ? /^([A-Z]{2}|[0-9]{2})$/.test(key)
          : RULE_KEYS[type].includes(key);
    const id = `${type}:${key}`;
    if (!ok || seen.has(id)) throw new BaseRequestError("invalid_rules");
    seen.add(id);
    return { tipo: type, chave: key, peso: weight };
  });
}

/** Alvos da fila diária: DDD (dois dígitos válidos) ou cidade com UF. */
export function parseTargets(value) {
  if (!Array.isArray(value) || value.length > MAX_TARGETS)
    throw new BaseRequestError("invalid_targets");
  const seen = new Set();
  return value.map((raw) => {
    const type = String(raw?.type ?? "");
    if (type === "ddd") {
      const key = String(raw?.key ?? "").replace(/\D/g, "");
      if (!DDD_SET.has(key) || seen.has(`ddd:${key}`))
        throw new BaseRequestError("invalid_targets");
      seen.add(`ddd:${key}`);
      return { tipo: "ddd", uf: "", chave: key };
    }
    if (type === "cidade") {
      const uf = String(raw?.uf ?? "")
        .trim()
        .toUpperCase();
      const key = normalizeCity(raw?.key);
      if (
        !/^[A-Z]{2}$/.test(uf) ||
        key.length < 2 ||
        key.length > 80 ||
        !/^[A-Z0-9' -]+$/.test(key)
      )
        throw new BaseRequestError("invalid_targets");
      const id = `cidade:${uf}:${key}`;
      if (seen.has(id)) throw new BaseRequestError("invalid_targets");
      seen.add(id);
      return { tipo: "cidade", uf, chave: key };
    }
    throw new BaseRequestError("invalid_targets");
  });
}

// ------------------------------------------------------------------ segmentos e prioridade

export const MAX_SEGMENTS = 30;
export const DEFAULT_BONUS = Object.freeze({ maximum: 20, step: 3 });

/** Bônus da posição do segmento: máximo - (ordem - 1) x passo, nunca abaixo de zero (espelha o SQL). */
export function segmentBonus(order, bonus = DEFAULT_BONUS) {
  const position = Math.max(1, Math.trunc(Number(order)) || 99);
  return Math.max(0, bonus.maximum - (position - 1) * bonus.step);
}

/**
 * Prioridade da fila = nota de afinidade (0-100) + bônus da posição do segmento (espelha
 * eva_base.prioridade). Função única: a fila diária e as Mensagens variadas usam esta.
 */
export function priorityOf(note, order, bonus = DEFAULT_BONUS) {
  return Math.min(200, Math.max(0, Math.trunc(Number(note)) || 0) + segmentBonus(order, bonus));
}

/** Horário do segmento: "8-10,14-16", horas cheias, entre 8h e 20h, até 3 janelas (espelha o SQL). */
export function validSchedule(value) {
  const text = String(value ?? "");
  if (!/^[0-9]{1,2}-[0-9]{1,2}(,[0-9]{1,2}-[0-9]{1,2}){0,2}$/.test(text)) return false;
  return text.split(",").every((part) => {
    const [from, to] = part.split("-").map(Number);
    return from >= 8 && to <= 20 && from < to;
  });
}

/** Segmentos vindos da tela: nome, CNAEs (prefixos de 2 a 7 números), ordem e horário. */
export function parseSegments(value) {
  if (!Array.isArray(value) || value.length < 1 || value.length > MAX_SEGMENTS)
    throw new BaseRequestError("invalid_segments");
  const keys = new Set();
  return value.map((raw) => {
    const key = String(raw?.key ?? "")
      .trim()
      .toLowerCase();
    const name = String(raw?.name ?? "").trim();
    const order = Number(raw?.order);
    const schedule = String(raw?.schedule ?? "8-20").trim();
    const cnaes = Array.isArray(raw?.cnaes)
      ? raw.cnaes.map((c) => String(c).replace(/\D/g, ""))
      : null;
    if (
      !/^[a-z0-9_]{2,40}$/.test(key) ||
      keys.has(key) ||
      name.length < 2 ||
      name.length > 60 ||
      !Number.isInteger(order) ||
      order < 1 ||
      order > 99 ||
      !validSchedule(schedule) ||
      !cnaes ||
      cnaes.length > 30 ||
      cnaes.some((c) => !/^[0-9]{2,7}$/.test(c))
    )
      throw new BaseRequestError("invalid_segments");
    keys.add(key);
    return {
      chave: key,
      nome: name,
      cnaes: [...new Set(cnaes)],
      ordem: order,
      horarios: schedule,
      ativo: raw?.active !== false,
    };
  });
}

/** Bônus da posição vindo da tela: máximo de 0 a 100 e passo de 0 a 50. */
export function parseBonus(value) {
  const maximum = Number(value?.maximum);
  const step = Number(value?.step);
  if (
    !Number.isInteger(maximum) ||
    maximum < 0 ||
    maximum > 100 ||
    !Number.isInteger(step) ||
    step < 0 ||
    step > 50
  )
    throw new BaseRequestError("invalid_segments");
  return { maximum, step };
}

export const SEGMENTS_SQL =
  "select chave, nome, cnaes, ordem, horarios, ativo from eva_base.segmento where produto = $1 order by ordem, chave";
export const PILOTS_SQL = `
select p.chave, p.nome, p.produto, p.meta_por_segmento, p.nota_minima, p.ativo, p.segmentos,
       pr.praca, pr.nome as praca_nome
from eva_base.piloto p
join eva_base.piloto_praca pr on pr.piloto = p.chave
order by p.chave, pr.praca`;
export const PILOT_COUNTS_SQL =
  "select piloto, praca, segmento, count(*)::int as n from eva_base.fila_piloto group by piloto, praca, segmento";

/** Situação do piloto: por praça e segmento, quantos já estão na fila e a meta. */
export function buildPilots(rows, counts, names) {
  const have = new Map(
    counts.map((c) => [`${c.piloto}/${c.praca}/${c.segmento}`, Number(c.n) || 0]),
  );
  const pilots = new Map();
  for (const r of rows) {
    const key = String(r.chave);
    if (!pilots.has(key))
      pilots.set(key, {
        key,
        name: String(r.nome),
        goal: Number(r.meta_por_segmento) || 0,
        minNote: Number(r.nota_minima) || 0,
        active: r.ativo === true,
        pracas: [],
      });
    pilots.get(key).pracas.push({
      key: String(r.praca),
      name: String(r.praca_nome),
      segments: (r.segmentos ?? []).map((seg) => ({
        key: String(seg),
        name: names.get(String(seg)) ?? String(seg),
        members: have.get(`${key}/${r.praca}/${seg}`) ?? 0,
      })),
    });
  }
  return [...pilots.values()];
}

export const REGION_SQL = `
select case when $2 = 'ddd' then f.ddd
            when $2 = 'segmento' then coalesce(a.segmento, '-')
            when $2 = 'praca' then coalesce(fp.praca, '-')
            else coalesce(f.uf, '--') || '/' || coalesce(f.cidade, '-') end as chave,
       count(*)::int as contatos,
       count(*) filter (where f.whatsapp_checado_em is not null)::int as validados,
       count(*) filter (where f.whatsapp_ativo is true)::int as validos,
       coalesce(round(avg(a.nota)), 0)::int as nota_media,
       count(*) filter (where f.disparos > 0)::int as disparados
from eva_base.ficha f
left join eva_base.afinidade a on a.ficha_id = f.id and a.produto = $1
left join eva_base.fila_piloto fp on fp.ficha_id = f.id and $2 = 'praca'
where ($2 <> 'praca' or fp.ficha_id is not null)
group by 1 order by contatos desc, chave limit 40`;

export const EXITS_SQL = `
select saida_motivo, count(*)::int as n from eva_base.ficha
where saida_motivo is not null group by saida_motivo`;

/**
 * Cria o acesso à base. `pool` é o do usuário de escrita do esquema eva_base (interface do `pg`:
 * `connect()` e `query()`).
 */
export function createBaseStore({ pool }) {
  /** Fila diária: uma página, só WhatsApp confirmado. */
  async function queue(payload) {
    const req = parseQueueRequest(payload);
    const rows = await inReadOnlyTx(pool, async (client) => {
      // Canal de venda por produto: a fila só serve produto de venda a distância (WhatsApp);
      // porta a porta (PAP) vem depois.
      const product = await client.query(
        "select canal, ativo from eva_base.produto where chave = $1",
        [req.product],
      );
      const found = product.rows?.[0];
      if (!found || found.ativo !== true) throw new BaseRequestError("product_not_active");
      if (found.canal !== "distancia") throw new BaseRequestError("product_channel_not_supported");
      const result = await client.query(req.onSend ? QUEUE_ON_SEND_SQL : QUEUE_SQL, [
        req.after[0],
        req.after[1],
        req.after[2],
        req.after[3],
        req.uf,
        req.city,
        req.cnaeLo,
        req.cnaeHi,
        req.product,
        req.limit + 1,
        req.pilot,
        req.personType,
        req.ifood,
      ]);
      return result.rows;
    });
    const page = rows.slice(0, req.limit);
    const last = page[page.length - 1];
    const nextCursor =
      rows.length > req.limit && last
        ? req.onSend
          ? `1.${last.balde}.0.${last.id}`
          : `${last.faixa}.${last.balde}.${last.ordem}.${last.id}`
        : null;
    return {
      rows: page.map((row) => toQueueContact(row, req.onSend)),
      nextCursor,
      observedAt: new Date().toISOString(),
      freshness: "UNKNOWN",
    };
  }

  /** Importa um lote já normalizado (dedup em banco por telefone e por CNPJ). */
  async function importRows(rawRows, { lote, seenPhones, seenCnpjs } = {}) {
    const { valid, rejected } = prepareImportRows(rawRows, { seenPhones, seenCnpjs });
    const batch = cleanBatchName(lote);
    const result = { received: rawRows.length, inserted: 0, merged: 0, rejected };
    for (const row of valid) {
      const out = await pool.query(UPSERT_SQL, [
        row.telefone,
        row.cnpj,
        row.nome,
        row.cidade,
        row.uf,
        row.cnae,
        "planilha",
        row.temIfood,
        row.isMei,
        row.optOut,
        batch,
        null, // situação na Receita: planilha não consulta a Receita
        false,
        null,
      ]);
      const code = out.rows?.[0]?.r;
      if (code === "inserida") result.inserted += 1;
      else if (code === "unida") result.merged += 1;
      else result.rejected.celular_invalido = (result.rejected.celular_invalido ?? 0) + 1;
    }
    return result;
  }

  /** Números do painel: por fonte e faixa, mais o ritmo e a saúde dos chips de checagem. */
  async function stats() {
    return cached("stats", 60_000, statsUncached);
  }

  async function statsUncached() {
    const {
      groups,
      chips,
      backlog,
      heartbeat,
      ifoodBaseEm,
      lastUpdatedAt,
      exits,
      publicFunnel,
      pilotRows,
      pilotCounts,
      segmentNames,
    } = await inReadOnlyTx(pool, async (client) => {
      const g = await client.query(STATS_SQL);
      const c = await client.query(CHIPS_SQL);
      const b = await client.query(QUEUE_BACKLOG_SQL);
      const h = await client.query(
        "select valor, atualizado_em from eva_base.estado where chave = 'job_batimento'",
      );
      const d = await client.query("select max(ifood_base_em)::text as d from eva_base.ficha");
      const u = await client.query(
        "select max(atualizado_em)::text as updated_at from eva_base.ficha",
      );
      const x = await client.query(EXITS_SQL);
      const fn = await client.query(
        "select count(*)::int as n from eva_base.ficha where funil is not null",
      );
      const pl = await client.query(PILOTS_SQL);
      const pc = await client.query(PILOT_COUNTS_SQL);
      const sg = await client.query("select chave, nome from eva_base.segmento");
      return {
        groups: g.rows,
        chips: c.rows,
        backlog: b.rows?.[0]?.n ?? 0,
        heartbeat: h.rows?.[0] ?? null,
        ifoodBaseEm: d.rows?.[0]?.d ?? null,
        lastUpdatedAt: u.rows?.[0]?.updated_at ?? null,
        exits: x.rows,
        publicFunnel: Number(fn.rows?.[0]?.n) || 0,
        pilotRows: pl.rows,
        pilotCounts: pc.rows,
        segmentNames: new Map(sg.rows.map((r) => [String(r.chave), String(r.nome)])),
      };
    });
    const lastBeat = heartbeat?.atualizado_em ? new Date(heartbeat.atualizado_em).getTime() : 0;
    const jobAlive = lastBeat > 0 && Date.now() - lastBeat < 5 * 60_000;
    const chipRows = chips.map((c) => ({
      id: String(c.chip_id),
      label: String(c.rotulo || c.chip_id),
      state: String(c.estado),
      ratePerMin: Number(c.ritmo_por_min) || 0,
      ceilingPerMin: Number(c.teto_por_min) || 0,
      pausedUntil: c.pausado_ate ? new Date(c.pausado_ate).toISOString() : null,
      lastError: c.ultimo_erro ? String(c.ultimo_erro) : null,
      lastErrorAt: c.ultimo_erro_em ? new Date(c.ultimo_erro_em).toISOString() : null,
      checkedToday: Number(c.checados_hoje) || 0,
      checkedTotal: Number(c.total_checados) || 0,
    }));
    const activeRate = chipRows
      .filter((c) => c.state === "ativo")
      .reduce((sum, c) => sum + c.ratePerMin, 0);
    return {
      groups: groups.map((g) => ({
        source: String(g.fonte),
        band: FAIXA_LABEL[Number(g.faixa)] ?? "P3",
        total: Number(g.total) || 0,
        validated: Number(g.validados) || 0,
        valid: Number(g.validos) || 0,
        dispatched: Number(g.disparados) || 0,
      })),
      chips: chipRows,
      ifoodBaseDate: ifoodBaseEm ? String(ifoodBaseEm) : null,
      lastUpdatedAt: lastUpdatedAt ? String(lastUpdatedAt) : null,
      // Contatos que saíram da lista: pediram para sair, baixa na Receita ou número sem WhatsApp.
      exits: exits.map((e) => ({ reason: String(e.saida_motivo), count: Number(e.n) || 0 })),
      // Órgão público, partido e associação política: guardados no funil Público/Licitação, fora do disparo.
      publicFunnel,
      pilots: buildPilots(pilotRows, pilotCounts, segmentNames),
      job: {
        alive: jobAlive,
        lastBeatAt: lastBeat ? new Date(lastBeat).toISOString() : null,
        ratePerMin: jobAlive ? activeRate : 0,
        waitingToCheck: Number(backlog) || 0,
      },
      observedAt: new Date().toISOString(),
      freshness: "UNKNOWN",
    };
  }

  /** Marca como entregues a uma campanha (não repete o mesmo contato por 90 dias). */
  async function markOffered(phones) {
    if (!Array.isArray(phones) || phones.length > QUEUE_PAGE_MAX) throw new BaseRequestError();
    const clean = phones.map(String).filter((p) => /^55[1-9][0-9]9[0-9]{8}$/.test(p));
    if (clean.length === 0) return { marked: 0 };
    const out = await pool.query("select eva_base.marcar_oferecidos($1::text[]) as n", [clean]);
    return { marked: Number(out.rows?.[0]?.n) || 0 };
  }

  // Contagens de painel varrem a base: cache curto para a tela não pesar na VPS.
  const cache = new Map();
  async function cached(key, ttlMs, fn) {
    const hit = cache.get(key);
    if (hit && Date.now() - hit.at < ttlMs) return hit.value;
    const value = await fn();
    cache.set(key, { at: Date.now(), value });
    return value;
  }

  /** Produto x DDD (ou cidade): contatos, validados, nota média e disparados. */
  async function regions({ product, by }) {
    const key = parseProduct(product);
    if (!["ddd", "cidade", "segmento", "praca"].includes(by)) throw new BaseRequestError();
    return cached(`regions:${key}:${by}`, 5 * 60_000, async () => {
      const rows = await inReadOnlyTx(
        pool,
        async (client) => (await client.query(REGION_SQL, [key, by])).rows,
      );
      return {
        product: key,
        by,
        rows: rows.map((r) => ({
          key: String(r.chave),
          contacts: Number(r.contatos) || 0,
          validated: Number(r.validados) || 0,
          valid: Number(r.validos) || 0,
          averageScore: Number(r.nota_media) || 0,
          dispatched: Number(r.disparados) || 0,
        })),
        observedAt: new Date().toISOString(),
        freshness: "UNKNOWN",
      };
    });
  }

  /** Produtos, pesos de afinidade e alvos da fila diária (a tela edita os pesos e os alvos). */
  async function getConfig(productValue) {
    const key = parseProduct(productValue);
    return inReadOnlyTx(pool, async (client) => {
      const products = (await client.query(PRODUCT_SQL)).rows;
      if (!products.some((p) => p.chave === key)) throw new BaseRequestError("product_not_found");
      const rules = (
        await client.query(
          "select tipo, chave, peso from eva_base.afinidade_regra where produto = $1 order by tipo, chave",
          [key],
        )
      ).rows;
      const targets = (
        await client.query(
          "select tipo, uf, chave from eva_base.fila_alvo where produto = $1 order by tipo, uf, chave",
          [key],
        )
      ).rows;
      return {
        product: key,
        products: products.map((p) => ({
          key: String(p.chave),
          name: String(p.nome),
          channel: String(p.canal),
          active: p.ativo === true,
          version: Number(p.versao) || 1,
        })),
        rules: rules.map((r) => ({
          type: String(r.tipo),
          key: String(r.chave),
          weight: Number(r.peso),
        })),
        targets: targets.map((t) => ({
          type: String(t.tipo),
          uf: String(t.uf),
          key: String(t.chave),
        })),
        observedAt: new Date().toISOString(),
        freshness: "UNKNOWN",
      };
    });
  }

  /** Grava os pesos e os alvos de um produto. A nota é refeita aos poucos, fora do horário de pico. */
  async function saveConfig({ product, rules, targets }) {
    const key = parseProduct(product);
    const cleanRules = parseRules(rules);
    const cleanTargets = parseTargets(targets);
    const client = await pool.connect();
    try {
      await client.query("begin");
      try {
        await client.query("select eva_base.definir_regras($1, $2::jsonb)", [
          key,
          JSON.stringify(cleanRules),
        ]);
        await client.query("select eva_base.definir_alvos($1, $2::jsonb)", [
          key,
          JSON.stringify(cleanTargets),
        ]);
        await client.query("commit");
      } catch (error) {
        await client.query("rollback").catch(() => undefined);
        throw error;
      }
    } finally {
      client.release();
    }
    cache.clear();
    return { saved: true, rules: cleanRules.length, targets: cleanTargets.length };
  }

  /** Segmentos do produto (tabela editável do dono) e o bônus da posição na prioridade da fila. */
  async function getSegments(productValue) {
    const key = parseProduct(productValue);
    return inReadOnlyTx(pool, async (client) => {
      const segs = (await client.query(SEGMENTS_SQL, [key])).rows;
      const bonusRow = (
        await client.query("select valor from eva_base.estado where chave = 'segmento_bonus'")
      ).rows?.[0];
      const funnel = (
        await client.query("select prefixo from eva_base.funil_cnae order by prefixo")
      ).rows;
      const bonus = {
        maximum: Number(bonusRow?.valor?.maximo ?? DEFAULT_BONUS.maximum),
        step: Number(bonusRow?.valor?.passo ?? DEFAULT_BONUS.step),
      };
      return {
        product: key,
        segments: segs.map((r) => ({
          key: String(r.chave),
          name: String(r.nome),
          cnaes: (r.cnaes ?? []).map(String),
          order: Number(r.ordem),
          schedule: String(r.horarios),
          active: r.ativo === true,
          bonus: segmentBonus(Number(r.ordem), bonus),
        })),
        bonus,
        publicFunnelPrefixes: funnel.map((r) => String(r.prefixo)),
        observedAt: new Date().toISOString(),
        freshness: "UNKNOWN",
      };
    });
  }

  /** Grava os segmentos (nome, CNAEs, ordem, horário) e o bônus; a nota é refeita aos poucos, à noite. */
  async function saveSegments({ product, segments, bonus }) {
    const key = parseProduct(product);
    const clean = parseSegments(segments);
    const cleanBonus = parseBonus(bonus);
    await pool.query("select eva_base.definir_segmentos($1, $2::jsonb, $3, $4)", [
      key,
      JSON.stringify(clean),
      cleanBonus.maximum,
      cleanBonus.step,
    ]);
    cache.clear();
    return { saved: true, segments: clean.length };
  }

  return {
    queue,
    importRows,
    stats,
    markOffered,
    regions,
    getConfig,
    saveConfig,
    getSegments,
    saveSegments,
  };
}
