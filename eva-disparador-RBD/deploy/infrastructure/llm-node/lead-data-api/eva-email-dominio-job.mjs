/**
 * Job noturno que checa MX dos domínios de e-mail da base (ver create-email-dominio.sql).
 * Pega domínios distintos de eva_base.email_ocorrencia sem checagem definitiva ou checados há mais
 * de EVA_EMAIL_DOMINIO_DIAS dias, em lotes, com concorrência baixa e timeout por consulta.
 * Erro temporário de DNS (timeout, SERVFAIL...) NÃO marca como inválido: guarda o erro, mantém
 * tem_mx nulo e tenta de novo depois do intervalo de espera.
 *
 * Ambiente: LEAD_BASE_DSN (usuário com escrita em eva_base).
 * Opcionais: EVA_EMAIL_DOMINIO_LOTE (500), EVA_EMAIL_DOMINIO_MAX (5000 por execução),
 *   EVA_EMAIL_DOMINIO_CONC (5), EVA_EMAIL_DOMINIO_TIMEOUT_MS (4000), EVA_EMAIL_DOMINIO_DIAS (30),
 *   EVA_EMAIL_DOMINIO_RETRY_H (24).
 * Nenhum e-mail completo vai para o log: só contagens.
 */
import { promises as dns } from "node:dns";
import { pathToFileURL } from "node:url";

const DOMINIO_RE = /^(?=.{4,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/;

/** Domínio do e-mail em minúsculas, ou null se não for um domínio consultável. */
export function extrairDominio(email) {
  if (typeof email !== "string") return null;
  const texto = email.trim().toLowerCase();
  const arroba = texto.lastIndexOf("@");
  if (arroba <= 0) return null;
  const dominio = texto.slice(arroba + 1).replace(/\.$/, "");
  return DOMINIO_RE.test(dominio) ? dominio : null;
}

const DEFINITIVOS = new Map([
  ["ENOTFOUND", "nxdomain"],
  ["ENODATA", "sem_mx"],
]);
const TEMPORARIOS = new Map([
  ["ETIMEOUT", "timeout"],
  ["ETIMEDOUT", "timeout"],
  ["ESERVFAIL", "servfail"],
  ["ECONNREFUSED", "recusado"],
  ["EREFUSED", "recusado"],
  ["EAI_AGAIN", "dns_indisponivel"],
  ["ECONNRESET", "conexao"],
  ["ENETUNREACH", "rede"],
  ["EHOSTUNREACH", "rede"],
  ["ECANCELLED", "cancelado"],
]);

/** Classifica erro do resolver: definitivo (domínio sem MX) ou temporário (tentar depois). */
export function classificarErro(error) {
  const code = String(error?.code ?? "");
  if (DEFINITIVOS.has(code)) return { tipo: "definitivo", erro: DEFINITIVOS.get(code) };
  if (TEMPORARIOS.has(code)) return { tipo: "temporario", erro: TEMPORARIOS.get(code) };
  // Código desconhecido: na dúvida é temporário, nunca invalida o domínio.
  return { tipo: "temporario", erro: code ? code.toLowerCase().slice(0, 40) : "desconhecido" };
}

/** Resolve MX com timeout próprio. Retorna { dominio, temMx, erro, definitivo }. */
export async function checarDominio(dominio, { resolver = dns.resolveMx, timeoutMs = 4000 } = {}) {
  let timer;
  try {
    const registros = await Promise.race([
      resolver(dominio),
      new Promise((_, reject) => {
        timer = setTimeout(
          () => reject(Object.assign(new Error("timeout"), { code: "ETIMEOUT" })),
          timeoutMs,
        );
      }),
    ]);
    // MX nulo (RFC 7505): exchange "." diz que o domínio não recebe e-mail.
    const validos = (registros ?? []).filter((r) => r?.exchange && r.exchange !== ".");
    if (validos.length === 0) {
      return {
        dominio,
        temMx: false,
        erro: registros?.length ? "mx_nulo" : "sem_mx",
        definitivo: true,
      };
    }
    return { dominio, temMx: true, erro: null, definitivo: true };
  } catch (error) {
    const c = classificarErro(error);
    const definitivo = c.tipo === "definitivo";
    return { dominio, temMx: definitivo ? false : null, erro: c.erro, definitivo };
  } finally {
    clearTimeout(timer);
  }
}

/** Roda `fn` sobre `itens` com no máximo `conc` em paralelo. */
export async function comConcorrencia(itens, conc, fn) {
  const resultados = new Array(itens.length);
  let proximo = 0;
  const workers = Array.from({ length: Math.min(conc, itens.length) }, async () => {
    while (proximo < itens.length) {
      const i = proximo++;
      resultados[i] = await fn(itens[i]);
    }
  });
  await Promise.all(workers);
  return resultados;
}

export const SELECIONAR_SQL = `
  select d.dominio
  from (
    select distinct split_part(email, '@', 2) as dominio
    from eva_base.email_ocorrencia
  ) d
  left join eva_base.email_dominio x on x.dominio = d.dominio
  where d.dominio <> ''
    and (x.dominio is null
      or ((x.checado_em is null or x.checado_em < now() - make_interval(days => $2))
          and (x.tentado_em is null or x.tentado_em < now() - make_interval(hours => $3))))
  order by x.checado_em nulls first, d.dominio
  limit $1`;

export const GRAVAR_SQL = `
  insert into eva_base.email_dominio (dominio, tem_mx, checado_em, tentado_em, erro)
  select r.dominio, r.tem_mx, case when r.definitivo then now() end, now(), r.erro
  from jsonb_to_recordset($1::jsonb) as r(dominio text, tem_mx boolean, definitivo boolean, erro text)
  on conflict (dominio) do update set
    tem_mx = case when excluded.checado_em is not null then excluded.tem_mx else eva_base.email_dominio.tem_mx end,
    checado_em = coalesce(excluded.checado_em, eva_base.email_dominio.checado_em),
    tentado_em = excluded.tentado_em,
    erro = excluded.erro`;

function intEnv(name, fallback) {
  const value = Number(process.env[name]);
  return Number.isFinite(value) && value > 0 ? Math.trunc(value) : fallback;
}

const log = (event, extra = {}) => console.log(JSON.stringify({ event, ...extra }));

export async function rodar({ pool, opcoes, resolver, agora = () => Date.now() }) {
  const { lote, max, conc, timeoutMs, dias, retryH } = opcoes;
  const inicio = agora();
  const total = { checados: 0, com_mx: 0, sem_mx: 0, temporarios: 0 };
  while (total.checados < max) {
    const { rows } = await pool.query(SELECIONAR_SQL, [
      Math.min(lote, max - total.checados),
      dias,
      retryH,
    ]);
    if (rows.length === 0) break;
    const resultados = await comConcorrencia(
      rows.map((r) => r.dominio),
      conc,
      (dominio) => checarDominio(dominio, { resolver, timeoutMs }),
    );
    await pool.query(GRAVAR_SQL, [
      JSON.stringify(
        resultados.map((r) => ({
          dominio: r.dominio,
          tem_mx: r.temMx,
          definitivo: r.definitivo,
          erro: r.erro,
        })),
      ),
    ]);
    for (const r of resultados) {
      total.checados++;
      if (!r.definitivo) total.temporarios++;
      else if (r.temMx) total.com_mx++;
      else total.sem_mx++;
    }
    log("email_dominio_lote", { ...total });
  }
  return { ...total, ms: agora() - inicio };
}

async function main() {
  if (!process.env.LEAD_BASE_DSN) {
    log("email_dominio_dsn_missing");
    process.exitCode = 1;
    return;
  }
  const { createPgPool } = await import("./postgres-adapter.mjs");
  const pool = await createPgPool(process.env.LEAD_BASE_DSN, { max: 2, readOnly: false });
  try {
    const resumo = await rodar({
      pool,
      opcoes: {
        lote: Math.min(intEnv("EVA_EMAIL_DOMINIO_LOTE", 500), 2000),
        max: intEnv("EVA_EMAIL_DOMINIO_MAX", 5000),
        conc: Math.min(intEnv("EVA_EMAIL_DOMINIO_CONC", 5), 20),
        timeoutMs: intEnv("EVA_EMAIL_DOMINIO_TIMEOUT_MS", 4000),
        dias: intEnv("EVA_EMAIL_DOMINIO_DIAS", 30),
        retryH: intEnv("EVA_EMAIL_DOMINIO_RETRY_H", 24),
      },
    });
    log("email_dominio_fim", resumo);
  } finally {
    await pool.end?.();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  main().catch(() => {
    log("email_dominio_crashed");
    process.exitCode = 1;
  });
}
