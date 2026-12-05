-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610190030_portal_attempts.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

-- L21 (Cruzeiro do Sul, Fase 2): segunda via e webhook do Asaas mais firmes.
--
-- 1. public_payment_portal_attempts: toda busca por CPF/CNPJ na segunda via,
--    exista ou não o cliente, fica registrada (só hashes, nunca o documento ou
--    o IP). O limite por IP e por documento é contado aqui, de forma atômica.
-- 2. Busca de documento que não é cliente devolve um desafio "isca" com a mesma
--    forma de resposta. A conferência do código da isca imita a do desafio
--    real (código inválido, bloqueio depois do limite, expiração), para a
--    tela não revelar se o documento é cliente.
-- 3. asaas_webhook_verify_token: empresa com conta Asaas própria (chave no
--    Vault) exige o próprio token do webhook. O token geral do projeto
--    (ASAAS_WEBHOOK_TOKEN) só vale para quem usa a conta geral do projeto.
begin;

-- ---------------------------------------------------------------------------
-- 1. Tentativas de busca na segunda via
-- ---------------------------------------------------------------------------
create table if not exists gestor.public_payment_portal_attempts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references gestor.organizations(id),
  request_ip_hash text not null check (length(request_ip_hash) between 1 and 128),
  identifier_type text not null check (identifier_type in ('CPF', 'CNPJ')),
  identifier_hash text not null check (length(identifier_hash) between 1 and 128),
  matched boolean,
  -- Desafio isca (documento que não é cliente).
  decoy_status text not null default 'NONE'
    check (decoy_status in ('NONE', 'PENDING', 'BLOCKED', 'EXPIRED')),
  decoy_attempts integer not null default 0 check (decoy_attempts >= 0),
  decoy_max_attempts integer not null default 5 check (decoy_max_attempts between 1 and 10),
  decoy_expires_at timestamptz,
  created_at timestamptz not null default timezone('utc', now())
);

create index if not exists public_payment_portal_attempts_ip_idx
  on gestor.public_payment_portal_attempts(organization_id, request_ip_hash, created_at);
create index if not exists public_payment_portal_attempts_identifier_idx
  on gestor.public_payment_portal_attempts(organization_id, identifier_hash, created_at);

-- Só o service_role (Edge Function) lê e grava. Sem política: anon e
-- authenticated não enxergam nada, mesmo com grant acidental.
alter table gestor.public_payment_portal_attempts enable row level security;
revoke all on gestor.public_payment_portal_attempts from public, anon, authenticated;
grant all on gestor.public_payment_portal_attempts to service_role;

-- Registra a busca se ela couber no limite. Conta todas as buscas da janela,
-- com ou sem cliente, por IP e por documento, dentro da organização.
create or replace function gestor.public_payment_portal_register_lookup(
  target_organization_id uuid,
  target_ip_hash text,
  target_identifier_type text,
  target_identifier_hash text,
  ip_limit integer default 10,
  identifier_limit integer default 5,
  window_minutes integer default 15
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz;
  v_ip_count integer;
  v_identifier_count integer;
  v_id uuid;
begin
  if target_organization_id is null
     or coalesce(target_ip_hash, '') = ''
     or coalesce(target_identifier_hash, '') = ''
     or target_identifier_type not in ('CPF', 'CNPJ') then
    raise exception 'Invalid portal lookup' using errcode = '22023';
  end if;
  ip_limit := least(greatest(coalesce(ip_limit, 10), 1), 100);
  identifier_limit := least(greatest(coalesce(identifier_limit, 5), 1), 50);
  window_minutes := least(greatest(coalesce(window_minutes, 15), 1), 1440);
  v_since := pg_catalog.timezone('utc', pg_catalog.now())
    - pg_catalog.make_interval(mins => window_minutes);

  -- Ordem fixa dos bloqueios (IP, depois documento): sem impasse entre buscas.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'portal_lookup_ip:' || target_organization_id::text || ':' || target_ip_hash, 0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'portal_lookup_identifier:' || target_organization_id::text || ':' || target_identifier_hash, 0));

  select count(*) into v_ip_count
  from gestor.public_payment_portal_attempts a
  where a.organization_id = target_organization_id
    and a.request_ip_hash = target_ip_hash
    and a.created_at >= v_since;
  select count(*) into v_identifier_count
  from gestor.public_payment_portal_attempts a
  where a.organization_id = target_organization_id
    and a.identifier_hash = target_identifier_hash
    and a.created_at >= v_since;

  -- A resposta é a mesma para os dois limites: não diz qual estourou.
  if v_ip_count >= ip_limit or v_identifier_count >= identifier_limit then
    return pg_catalog.jsonb_build_object('allowed', false);
  end if;

  insert into gestor.public_payment_portal_attempts (
    organization_id, request_ip_hash, identifier_type, identifier_hash
  ) values (
    target_organization_id, target_ip_hash, target_identifier_type, target_identifier_hash
  )
  returning id into v_id;

  return pg_catalog.jsonb_build_object('allowed', true, 'attemptId', v_id);
end;
$$;

-- Marca o resultado da busca. Sem cliente, arma o desafio isca (o id da
-- tentativa é o challengeId devolvido à tela).
create or replace function gestor.public_payment_portal_finish_lookup(
  target_attempt_id uuid,
  target_matched boolean,
  target_max_attempts integer default 5,
  target_expires_at timestamptz default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  update gestor.public_payment_portal_attempts a
  set matched = coalesce(target_matched, false),
      decoy_status = case when coalesce(target_matched, false) then 'NONE' else 'PENDING' end,
      decoy_max_attempts = least(greatest(coalesce(target_max_attempts, 5), 1), 10),
      decoy_expires_at = case
        when coalesce(target_matched, false) then null
        else coalesce(
          target_expires_at,
          pg_catalog.timezone('utc', pg_catalog.now()) + interval '10 minutes'
        )
      end
  where a.id = target_attempt_id
    and a.matched is null;
end;
$$;

-- Conferência do código de um desafio isca. Nunca há código certo. Imita o
-- desafio real: código inválido, bloqueio no limite e, depois, expirado.
-- NOT_FOUND quando o id não é de uma isca.
create or replace function gestor.public_payment_portal_verify_decoy(target_attempt_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row gestor.public_payment_portal_attempts%rowtype;
  v_attempts integer;
begin
  select * into v_row
  from gestor.public_payment_portal_attempts a
  where a.id = target_attempt_id
  for update;
  if not found or v_row.decoy_status = 'NONE' then
    return 'NOT_FOUND';
  end if;
  if v_row.decoy_status <> 'PENDING'
     or v_row.decoy_expires_at is null
     or v_row.decoy_expires_at <= pg_catalog.timezone('utc', pg_catalog.now()) then
    update gestor.public_payment_portal_attempts
    set decoy_status = 'EXPIRED'
    where id = v_row.id;
    return 'EXPIRED';
  end if;
  v_attempts := v_row.decoy_attempts + 1;
  update gestor.public_payment_portal_attempts
  set decoy_attempts = v_attempts,
      decoy_status = case when v_attempts >= v_row.decoy_max_attempts then 'BLOCKED' else 'PENDING' end
  where id = v_row.id;
  return case when v_attempts >= v_row.decoy_max_attempts then 'BLOCKED' else 'INVALID' end;
end;
$$;

revoke all on function gestor.public_payment_portal_register_lookup(uuid, text, text, text, integer, integer, integer)
  from public, anon, authenticated;
revoke all on function gestor.public_payment_portal_finish_lookup(uuid, boolean, integer, timestamptz)
  from public, anon, authenticated;
revoke all on function gestor.public_payment_portal_verify_decoy(uuid)
  from public, anon, authenticated;
grant execute on function gestor.public_payment_portal_register_lookup(uuid, text, text, text, integer, integer, integer)
  to service_role;
grant execute on function gestor.public_payment_portal_finish_lookup(uuid, boolean, integer, timestamptz)
  to service_role;
grant execute on function gestor.public_payment_portal_verify_decoy(uuid)
  to service_role;

-- ---------------------------------------------------------------------------
-- 3. Token do webhook do Asaas por empresa
-- ---------------------------------------------------------------------------
-- Parte da versão de 202610170002. Mudanças: lê o token e a chave da empresa
-- direto do Vault (o token próprio vale mesmo sem a chave cadastrada) e
-- devolve TOKEN_REQUIRED quando a empresa tem conta Asaas própria sem token.
-- Comparação em tempo constante sobre os digests; o segredo nunca sai do banco.
create or replace function gestor.asaas_webhook_verify_token(
  target_organization_id uuid,
  supplied_token text
)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_expected text;
  v_has_own_account boolean := false;
  v_left bytea;
  v_right bytea;
  v_difference integer := 0;
begin
  if target_organization_id is null or supplied_token is null or length(supplied_token) = 0 then
    return 'MISMATCH';
  end if;
  -- A organização do externalReference precisa existir antes de qualquer gravação.
  if not exists (select 1 from gestor.organizations o where o.id = target_organization_id) then
    return 'UNKNOWN_ORGANIZATION';
  end if;
  -- Sem Vault (ambiente local mínimo): cai no token geral, como antes.
  if pg_catalog.to_regclass('vault.decrypted_secrets') is null then
    return 'NOT_CONFIGURED';
  end if;

  select nullif(ds.decrypted_secret, '') into v_expected
  from vault.decrypted_secrets ds
  where ds.name = 'gestor_asaas_webhook_token:' || target_organization_id::text;

  select exists (
    select 1
    from vault.decrypted_secrets ds
    where ds.name = 'gestor_asaas_api_key:' || target_organization_id::text
      and coalesce(ds.decrypted_secret, '') <> ''
  ) into v_has_own_account;

  if v_expected is null then
    -- Conta própria sem token: o token geral do projeto não vale para ela.
    return case when v_has_own_account then 'TOKEN_REQUIRED' else 'NOT_CONFIGURED' end;
  end if;

  v_left := pg_catalog.sha256(pg_catalog.convert_to(supplied_token, 'UTF8'));
  v_right := pg_catalog.sha256(pg_catalog.convert_to(v_expected, 'UTF8'));
  for i in 0..31 loop
    v_difference := v_difference | (pg_catalog.get_byte(v_left, i) # pg_catalog.get_byte(v_right, i));
  end loop;
  return case when v_difference = 0 then 'MATCH' else 'MISMATCH' end;
end;
$$;

revoke all on function gestor.asaas_webhook_verify_token(uuid, text) from public, anon, authenticated;
grant execute on function gestor.asaas_webhook_verify_token(uuid, text) to service_role;

commit;

reset search_path;
