-- Supressão sincronizada da EVA no Cofre (banco mega_data, schema eva_base). Frente B do contrato.
--
-- Quem sai (opt-out) em qualquer canal não volta a nenhuma lista (LGPD). O job
-- eva-supressao-sync-job.mjs grava aqui, em modo pull, os opt-outs ativos da EVA. A fila de
-- disparo usa eva_base.suprimido(...) ou a view eva_base.supressao_bloqueio para bloquear.
-- Aditivo e idempotente; as tabelas receita_* não são alteradas.

begin;

create schema if not exists eva_base;

create table if not exists eva_base.supressao (
  id bigint generated always as identity primary key,
  origem text not null,                -- eva_crm | eva_email | manual ...
  origem_ref text not null,            -- chave estável na origem (ex.: crm:<uuid>); torna o job idempotente
  canal text not null check (canal in ('email', 'whatsapp', 'sms', 'ligacao', 'todos')),
  cnpj text check (cnpj is null or cnpj ~ '^[0-9]{14}$'),
  email text check (email is null or email = lower(btrim(email))),
  telefone text check (telefone is null or telefone ~ '^[0-9]{10,15}$'),
  destination_hash text check (destination_hash is null or destination_hash ~ '^[0-9a-f]{64}$'),
  motivo text,
  criado_em timestamptz not null,
  sincronizado_em timestamptz not null default now(),
  constraint supressao_chave_presente
    check (cnpj is not null or email is not null or telefone is not null or destination_hash is not null),
  unique (origem, origem_ref)
);
create index if not exists supressao_cnpj_idx on eva_base.supressao (cnpj) where cnpj is not null;
create index if not exists supressao_email_idx on eva_base.supressao (email) where email is not null;
create index if not exists supressao_telefone_idx on eva_base.supressao (telefone) where telefone is not null;
create index if not exists supressao_hash_idx on eva_base.supressao (destination_hash)
  where destination_hash is not null;

-- Cursor do pull (uma linha por fonte).
create table if not exists eva_base.supressao_cursor (
  fonte text primary key,
  ultimo_ts timestamptz not null default '-infinity',
  ultima_chave text not null default '',
  atualizado_em timestamptz not null default now()
);

-- Hash igual ao da EVA: sha256 do e-mail em lower(btrim) e do telefone canônico (55+DDD+número).
create or replace view eva_base.supressao_bloqueio as
select id, canal, cnpj, email, telefone, destination_hash,
  coalesce(destination_hash,
    case when email is not null then encode(sha256(convert_to(email, 'UTF8')), 'hex') end,
    case when telefone is not null then encode(sha256(convert_to(telefone, 'UTF8')), 'hex') end
  ) as hash_efetivo
from eva_base.supressao;

-- true se qualquer chave informada está suprimida no canal (ou em 'todos').
create or replace function eva_base.suprimido(
  p_canal text, p_cnpj text default null, p_email text default null, p_telefone text default null
) returns boolean
language sql
stable
as $$
  select exists (
    select 1 from eva_base.supressao s
    where s.canal in (p_canal, 'todos')
      and (
        (p_cnpj is not null and s.cnpj = p_cnpj)
        or (p_email is not null and (s.email = lower(btrim(p_email))
          or s.destination_hash = encode(sha256(convert_to(lower(btrim(p_email)), 'UTF8')), 'hex')))
        or (p_telefone is not null and (s.telefone = p_telefone
          or s.destination_hash = encode(sha256(convert_to(p_telefone, 'UTF8')), 'hex')))
      )
  );
$$;

commit;
