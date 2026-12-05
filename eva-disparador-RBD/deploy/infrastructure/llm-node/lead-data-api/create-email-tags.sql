-- Tags de e-mail da base da Receita (Cofre, banco mega_data).
--
-- Marca só o E-MAIL, nunca o lead: o CNPJ/telefone continuam na base e seguem elegíveis para
-- WhatsApp. `email_elegivel = false` tira apenas o endereço dos disparos de e-mail.
--   repetido: o mesmo e-mail aparece em 2+ CNPJs (soma das cidades já processadas)
--   contador: e-mail de escritório de contabilidade (CNAE 6920-6/01 ou 6920-6/02, Brasil todo)
--             ou com palavra de contabilidade no endereço
--   gratuito: gmail, hotmail etc. (informativo; não tira a elegibilidade)
--
-- As tabelas receita_* não são alteradas. Tudo fica no schema eva_base e é idempotente.
-- Execução: eva-email-tags-job.sh (cron noturno na VPS), cidade por cidade da fila.

begin;

create schema if not exists eva_base;

-- E-mails de escritórios de contabilidade (fonte: CNAE principal 6920-6/01 e 6920-6/02).
create table if not exists eva_base.email_contabil (
  email text primary key,
  atualizado_em timestamptz not null default now()
);

-- Quantos CNPJs ativos usam cada e-mail, por município processado.
create table if not exists eva_base.email_ocorrencia (
  email text not null,
  uf text not null,
  municipio text not null,
  cnpjs integer not null,
  cnpjs_mei integer not null,
  atualizado_em timestamptz not null default now(),
  primary key (email, municipio)
);
create index if not exists email_ocorrencia_municipio_idx on eva_base.email_ocorrencia (municipio);

-- Fila de cidades do job noturno.
create table if not exists eva_base.email_tag_fila (
  uf text not null,
  municipio text not null,
  descricao text,
  ativo boolean not null default true,
  ultima_execucao timestamptz,
  ultima_duracao_ms integer,
  ultimo_total integer,
  primary key (uf, municipio)
);

create or replace view eva_base.email_tag as
with soma as (
  select email, sum(cnpjs)::integer as cnpjs, sum(cnpjs_mei)::integer as cnpjs_mei,
    max(atualizado_em) as atualizado_em
  from eva_base.email_ocorrencia
  group by email
)
select s.email, s.cnpjs, s.cnpjs_mei,
  s.cnpjs >= 2 as repetido,
  (c.email is not null
    or s.email ~ '(contab|contador|contabil|escritorio|assessoria|fiscal|tribut|cont\.|crc)') as contador,
  s.email ~ '@(gmail|hotmail|outlook|yahoo|live|icloud|uol|bol|terra|ig)\.' as gratuito,
  not (s.cnpjs >= 2 or c.email is not null
    or s.email ~ '(contab|contador|contabil|escritorio|assessoria|fiscal|tribut|cont\.|crc)') as email_elegivel,
  array_remove(array[
    case when s.cnpjs >= 2 then 'repetido' end,
    case when c.email is not null then 'cnae_contabilidade' end,
    case when s.email ~ '(contab|contador|contabil|escritorio|assessoria|fiscal|tribut|cont\.|crc)'
      then 'palavra_contabil' end
  ], null) as motivos,
  s.atualizado_em
from soma s
left join eva_base.email_contabil c on c.email = s.email;

-- Recarrega a lista de e-mails de contabilidade (usa o índice de CNAE).
create or replace function eva_base.atualizar_email_contabil()
returns integer
language plpgsql
as $$
declare v_total integer;
begin
  create temp table tmp_contabil on commit drop as
    select distinct lower(btrim(email)) as email
    from public.receita_estabelecimentos
    where cnae_fiscal_principal in ('6920601', '6920602')
      and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$';
  delete from eva_base.email_contabil c where not exists (select 1 from tmp_contabil t where t.email = c.email);
  insert into eva_base.email_contabil (email)
    select email from tmp_contabil
    on conflict (email) do update set atualizado_em = now();
  select count(*) into v_total from eva_base.email_contabil;
  return v_total;
end;
$$;

-- Recalcula as ocorrências de e-mail de um município (usa o índice uf + municipio).
create or replace function eva_base.atualizar_email_tags(p_uf text, p_municipio text)
returns integer
language plpgsql
as $$
declare v_total integer; v_inicio timestamptz := clock_timestamp();
begin
  delete from eva_base.email_ocorrencia where municipio = p_municipio;
  insert into eva_base.email_ocorrencia (email, uf, municipio, cnpjs, cnpjs_mei)
    select lower(btrim(e.email)), p_uf, p_municipio, count(*),
      count(*) filter (where s.opcao_mei = 'S' and s.data_exclusao_mei is null)
    from public.receita_estabelecimentos e
    left join public.receita_simples s on s.cnpj_basico = e.cnpj_basico
    where e.uf = p_uf and e.municipio = p_municipio and e.situacao_cadastral = '02'
      and e.email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'
    group by 1;
  get diagnostics v_total = row_count;
  update eva_base.email_tag_fila
    set ultima_execucao = now(), ultimo_total = v_total,
        ultima_duracao_ms = (extract(epoch from clock_timestamp() - v_inicio) * 1000)::integer
    where uf = p_uf and municipio = p_municipio;
  return v_total;
end;
$$;

-- Piloto: Curitiba.
insert into eva_base.email_tag_fila (uf, municipio, descricao)
  values ('PR', '7535', 'CURITIBA')
  on conflict do nothing;

commit;
