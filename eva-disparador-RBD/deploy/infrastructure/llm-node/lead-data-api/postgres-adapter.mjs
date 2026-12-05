/**
 * Adaptador Postgres do nó privado do Cofre: SÓ a operação `contacts` (público de MEI para campanha).
 *
 * Regras:
 * - SQL fixo, escrito aqui; nenhum texto de quem chama entra no SQL (tudo vai por parâmetro);
 * - transação somente leitura, statement_timeout por consulta, usuário de banco read-only;
 * - nada de dado pessoal em log: este módulo nunca escreve em console;
 * - o telefone só sai por esta operação, para o servidor da Eva (HMAC), nunca para o navegador.
 *
 * Fonte (mega_data, esquema `public`, dados abertos da Receita):
 *   receita_estabelecimentos (situação, UF, município, CNAE, DDD/telefone 1 e 2, nome fantasia)
 *   receita_simples          (opcao_mei = 'S' e data_exclusao_mei nula = MEI ativo no Simples)
 *   receita_empresas         (razão social)
 *   receita_municipios       (código -> nome)
 *
 * Paginação: por faixas de CNPJ (keyset). O cursor é o último CNPJ já examinado (14 dígitos).
 * Cada consulta olha uma faixa de WINDOW_BASICOS bases de CNPJ, o que deixa o plano rápido
 * (índice de UF + índice do CNPJ) mesmo em UF pequena. O adaptador encadeia faixas até juntar
 * o limite pedido ou esgotar o orçamento de tempo; nesse caso devolve o que achou e o cursor.
 */

export const CONTACTS_PAGE_MAX = 200;
export const WINDOW_BASICOS = 1_000_000;
export const MAX_BASICO = 100_000_000;
export const DEFAULT_BUDGET_MS = 5_000;
export const STATEMENT_TIMEOUT_MS = 5_000;

/** DDDs válidos no Brasil (Anatel). */
export const VALID_DDDS = Object.freeze([
  ..."11 12 13 14 15 16 17 18 19 21 22 24 27 28 31 32 33 34 35 37 38 41 42 43 44 45 46 47 48 49 51 53 54 55 61 62 63 64 65 66 67 68 69 71 73 74 75 77 79 81 82 83 84 85 86 87 88 89 91 92 93 94 95 96 97 98 99".split(
    " ",
  ),
]);
const DDD_SET = new Set(VALID_DDDS);

export class ContactsRequestError extends Error {
  constructor(code = "invalid_request") {
    super(code);
    this.name = "ContactsRequestError";
    this.code = code;
  }
}

/**
 * Celular válido no formato 55 + DDD + 9 + 8 dígitos, ou null.
 * A Receita guarda o número sem o nono dígito: 8 dígitos começando em 6 a 9 são celulares antigos,
 * e a regra da Anatel é prefixar 9 (conferido contra a base de leads: os números batem).
 * 9 dígitos começando em 9 já vêm completos. Fixo (começa em 2 a 5) e lixo saem.
 */
export function normalizeMobile(ddd, number) {
  const d = String(ddd ?? "").trim();
  const n = String(number ?? "").trim();
  if (!DDD_SET.has(d)) return null;
  let local = null;
  if (/^[6-9][0-9]{7}$/.test(n)) local = `9${n}`;
  else if (/^9[0-9]{8}$/.test(n)) local = n;
  if (!local) return null;
  if (/^(\d)\1+$/.test(local)) return null;
  return `55${d}${local}`;
}

/** Primeiro celular válido entre telefone 1 e telefone 2. */
export function pickMobile(row) {
  return normalizeMobile(row.ddd1, row.telefone1) ?? normalizeMobile(row.ddd2, row.telefone2);
}

/**
 * Nome para a mensagem. MEI tem razão social "NOME 12345678901" (CPF no fim): o CPF nunca sai.
 */
export function cleanName(fantasia, razao) {
  const strip = (value) =>
    String(value ?? "")
      .replace(/\b\d{11}\b/g, " ")
      .replace(/\d{3}\.?\d{3}\.?\d{3}-?\d{2}/g, " ")
      .replace(/\s+/g, " ")
      .trim();
  return strip(fantasia).slice(0, 120) || strip(razao).slice(0, 120);
}

/** Cidade como a Receita escreve: maiúsculas, sem acento, apóstrofo simples. */
export function normalizeCity(value) {
  return String(value ?? "")
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[‘’´`]/g, "'")
    .toUpperCase()
    .replace(/\s+/g, " ")
    .trim();
}

/** Valida o pedido `contacts` e devolve só o que a consulta usa. */
export function parseContactsRequest(payload) {
  const filters = payload?.filters ?? {};
  if (filters.source != null && String(filters.source).toUpperCase() !== "RECEITA")
    throw new ContactsRequestError();
  if (filters.mei != null && String(filters.mei).toUpperCase() !== "YES")
    throw new ContactsRequestError();
  if (filters.activeOnly != null && filters.activeOnly !== true) throw new ContactsRequestError();
  if (filters.phone != null && String(filters.phone).toUpperCase() !== "VALID_MOBILE")
    throw new ContactsRequestError();

  const uf =
    filters.uf == null || filters.uf === "" ? null : String(filters.uf).trim().toUpperCase();
  if (uf !== null && !/^[A-Z]{2}$/.test(uf)) throw new ContactsRequestError();

  let city = null;
  if (filters.city != null && String(filters.city).trim() !== "") {
    city = normalizeCity(filters.city);
    if (city.length < 2 || city.length > 80 || !/^[A-Z0-9' -]+$/.test(city))
      throw new ContactsRequestError();
    if (uf === null) throw new ContactsRequestError("uf_required_for_city");
  }

  let cnaeLo = null;
  let cnaeHi = null;
  if (filters.cnae != null && String(filters.cnae).trim() !== "") {
    const digits = String(filters.cnae).replace(/\D/g, "");
    if (digits.length < 2 || digits.length > 7) throw new ContactsRequestError();
    cnaeLo = digits.padEnd(7, "0");
    cnaeHi = digits.padEnd(7, "9");
  }

  const limit = Math.max(1, Math.min(Math.trunc(Number(payload?.limit)) || 1, CONTACTS_PAGE_MAX));

  let cursorBasico = -1; // examinado até aqui; -1 = começo
  let cursor = "";
  if (payload?.cursor != null && payload.cursor !== "") {
    if (typeof payload.cursor !== "string" || !/^[0-9]{14}$/.test(payload.cursor))
      throw new ContactsRequestError();
    cursor = payload.cursor;
    cursorBasico = Number(cursor.slice(0, 8));
  }
  return { uf, city, cnaeLo, cnaeHi, limit, cursor, cursorBasico };
}

/** Consulta fixa. $1 após o cursor, $2 antes do fim da faixa, $3 UF, $4 cidade, $5/$6 CNAE, $7 limite, $8 DDDs. */
export const CONTACTS_SQL = `
with page as (
  select e.cnpj_digits, e.cnpj_basico, e.nome_fantasia, e.cnae_fiscal_principal, e.uf, e.municipio,
         e.ddd1, e.telefone1, e.ddd2, e.telefone2
  from receita_estabelecimentos e
  join receita_simples s
    on s.cnpj_basico = e.cnpj_basico and s.opcao_mei = 'S' and s.data_exclusao_mei is null
  where e.situacao_cadastral = '02'
    and e.cnpj_digits > $1 and e.cnpj_digits < $2
    and ($3::text is null or e.uf = $3)
    and ($4::text is null or e.municipio in (select codigo from receita_municipios where descricao = $4))
    and ($5::text is null or (e.cnae_fiscal_principal >= $5 and e.cnae_fiscal_principal <= $6))
    and (
      (e.ddd1 = any($8::text[]) and e.telefone1 ~ '^([6-9][0-9]{7}|9[0-9]{8})$')
      or (e.ddd2 = any($8::text[]) and e.telefone2 ~ '^([6-9][0-9]{7}|9[0-9]{8})$')
    )
  order by e.cnpj_digits
  limit $7
)
select p.cnpj_digits, p.nome_fantasia, emp.razao_social, p.cnae_fiscal_principal, p.uf,
       m.descricao as cidade, p.ddd1, p.telefone1, p.ddd2, p.telefone2
from page p
left join receita_empresas emp on emp.cnpj_basico = p.cnpj_basico
left join receita_municipios m on m.codigo = p.municipio
order by p.cnpj_digits`;

function windowBounds(afterBasico) {
  // Faixa [início, fim) em bases de CNPJ, alinhada em múltiplos de WINDOW_BASICOS.
  const start = Math.max(0, afterBasico);
  const endBasico = Math.min(MAX_BASICO, (Math.floor(start / WINDOW_BASICOS) + 1) * WINDOW_BASICOS);
  return endBasico;
}

const pad8 = (n) => String(n).padStart(8, "0");
/** Maior CNPJ da faixa que termina antes de `endBasico`. */
const lastKeyBefore = (endBasico) => `${pad8(endBasico - 1)}999999`;

function toContact(row) {
  const phone = pickMobile(row);
  if (!phone) return null;
  return {
    cnpj: String(row.cnpj_digits),
    name: cleanName(row.nome_fantasia, row.razao_social),
    phone,
    city: String(row.cidade ?? "").slice(0, 80),
    uf: String(row.uf ?? "").slice(0, 2),
    cnae: String(row.cnae_fiscal_principal ?? "").slice(0, 7),
  };
}

/**
 * Cria o adaptador. `pool` precisa de `connect()` que devolva um cliente com `query` e `release`
 * (interface do `pg`). Em produção vem de createPgPool; nos testes é um falso.
 */
export function createContactsAdapter({
  pool,
  budgetMs = DEFAULT_BUDGET_MS,
  now = () => Date.now(),
}) {
  async function runWindow(client, req, afterKey, endBasico, want) {
    const upper = `${pad8(endBasico)}000000`;
    await client.query("begin read only");
    try {
      await client.query(`set local statement_timeout = ${STATEMENT_TIMEOUT_MS}`);
      const result = await client.query(CONTACTS_SQL, [
        afterKey,
        upper,
        req.uf,
        req.city,
        req.cnaeLo,
        req.cnaeHi,
        want + 1,
        VALID_DDDS,
      ]);
      return result.rows;
    } finally {
      await client.query("rollback").catch(() => undefined);
    }
  }

  async function contacts(payload) {
    const req = parseContactsRequest(payload);
    const started = now();
    const client = await pool.connect();
    try {
      const rows = [];
      let afterKey = req.cursor; // '' no começo: todo CNPJ é maior
      // Cursor terminado em 999999 = esse CNPJ-base já foi todo examinado: começa no próximo.
      let afterBasico =
        req.cursorBasico < 0 ? 0 : req.cursorBasico + (req.cursor.endsWith("999999") ? 1 : 0);
      let nextCursor = null;
      for (;;) {
        const endBasico = windowBounds(afterBasico);
        const need = req.limit - rows.length;
        const found = await runWindow(client, req, afterKey, endBasico, need);
        const take = found.slice(0, need);
        for (const row of take) {
          const contact = toContact(row);
          if (contact) rows.push(contact);
        }
        if (found.length > need) {
          // A faixa ainda tem mais: continua do último CNPJ entregue.
          nextCursor = String(take[take.length - 1].cnpj_digits);
          break;
        }
        // Faixa esgotada.
        if (endBasico >= MAX_BASICO) {
          nextCursor = null;
          break;
        }
        afterKey = lastKeyBefore(endBasico);
        afterBasico = endBasico;
        nextCursor = afterKey;
        if (rows.length >= req.limit || now() - started >= budgetMs) break;
      }
      return { rows, nextCursor, observedAt: new Date().toISOString(), freshness: "UNKNOWN" };
    } finally {
      client.release();
    }
  }

  return { contacts };
}

/** Cria o pool do `pg` (carregado só quando preciso) com usuário read-only. Nunca imprime o DSN. */
export async function createPgPool(dsn, { max = 4, readOnly = true } = {}) {
  if (!dsn) throw new Error("LEAD_DATA_SOURCE_DSN_MISSING");
  const pg = await import("pg");
  const Pool = pg.Pool ?? pg.default?.Pool;
  const pool = new Pool({
    connectionString: dsn,
    max,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 3_000,
    statement_timeout: STATEMENT_TIMEOUT_MS,
    query_timeout: STATEMENT_TIMEOUT_MS + 2_000,
    application_name: "eva-lead-data-api",
    ...(readOnly ? { options: "-c default_transaction_read_only=on" } : {}),
  });
  // Erro de conexão ociosa não pode derrubar o processo nem vazar o DSN.
  pool.on("error", () => undefined);
  return pool;
}
