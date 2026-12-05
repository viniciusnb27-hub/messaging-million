-- Domínios de e-mail que recebem e-mail (Cofre, banco mega_data).
--
-- Reduz bounce sem verificador pago: se o domínio do e-mail não tem registro MX, o endereço não
-- recebe. Só o DOMÍNIO é checado (nenhum e-mail individual vai para fora).
--   tem_mx:     true = tem MX; false = DNS confirmou que não tem (NXDOMAIN/sem MX);
--               null = ainda não checado ou erro temporário de DNS (nunca vira "inválido").
--   checado_em: quando o DNS respondeu de forma definitiva; null enquanto só houve erro temporário.
--   tentado_em: última tentativa (inclusive com erro temporário), para não repetir toda noite.
--   erro:       motivo curto da última resposta (sem_mx, nxdomain, mx_nulo, timeout, servfail...).
--
-- Não altera create-email-tags.sql nem as tabelas receita_*. Idempotente.
-- Execução: eva-email-dominio-job.mjs (cron noturno na VPS, aplicado pela coordenação).

begin;

create schema if not exists eva_base;

create table if not exists eva_base.email_dominio (
  dominio text primary key,
  tem_mx boolean,
  checado_em timestamptz,
  tentado_em timestamptz,
  erro text
);
create index if not exists email_dominio_checado_idx on eva_base.email_dominio (checado_em);

-- Tag de e-mail + resultado do MX. email_elegivel_mx = tag elegível e domínio não confirmado
-- sem MX (sem checagem ou erro temporário não bloqueia).
create or replace view eva_base.email_tag_dominio as
select t.*,
  split_part(t.email, '@', 2) as dominio,
  d.tem_mx,
  d.checado_em as dominio_checado_em,
  d.erro as dominio_erro,
  (t.email_elegivel and coalesce(d.tem_mx, true)) as email_elegivel_mx
from eva_base.email_tag t
left join eva_base.email_dominio d on d.dominio = split_part(t.email, '@', 2);

commit;
