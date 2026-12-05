-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610180030_public_entry_limits.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente L8: limite das entradas públicas (autocadastro).
--
-- O autocadastro (Edge Function public-onboarding) não recebe JWT. Para que
-- ninguém de fora grave cadastros em outra empresa nem inunde a base:
-- - a empresa sai do domínio (config.domains com kind ONBOARDING) do tenant
--   ACTIVE, nunca de um parâmetro livre;
-- - o tenant precisa ter o módulo public_onboarding (e o direito do módulo não
--   pode estar desligado em tenant_module_entitlements);
-- - há limite por IP (todas as empresas), por telefone (por empresa) e um teto
--   de cadastros por empresa na janela, que vale mesmo se alguém trocar de IP e
--   de telefone a cada pedido.
--
-- A tabela guarda só hashes com pepper (HMAC calculado na Edge Function); o IP
-- e o telefone nunca chegam aqui em claro. Nada é público: só service_role.

create table if not exists gestor.public_entry_attempts (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid references gestor.organizations(id) on delete cascade,
  entry_point text not null check (entry_point in ('PUBLIC_ONBOARDING')),
  subject_kind text not null check (subject_kind in ('IP', 'PHONE')),
  subject_hash text not null check (subject_hash ~ '^[0-9a-f]{64}$'),
  outcome text not null check (outcome in ('ACCEPTED', 'UNAVAILABLE')),
  attempted_at timestamptz not null default timezone('utc', now())
);

create index if not exists public_entry_attempts_subject_idx
  on gestor.public_entry_attempts (entry_point, subject_kind, subject_hash, attempted_at desc);
create index if not exists public_entry_attempts_org_idx
  on gestor.public_entry_attempts (organization_id, entry_point, subject_kind, attempted_at desc);
create index if not exists public_entry_attempts_attempted_at_idx
  on gestor.public_entry_attempts (attempted_at);

alter table gestor.public_entry_attempts enable row level security;
-- Sem políticas: anon e authenticated não leem nem gravam. Só service_role
-- (que ignora RLS) via as funções abaixo.
revoke all on gestor.public_entry_attempts from public, anon, authenticated;
grant select, insert, delete on gestor.public_entry_attempts to service_role;

-- Limpeza: apaga tentativas mais antigas que a retenção (padrão 2 dias, entre
-- 1 hora e 30 dias). Também roda em lotes pequenos a cada cadastro.
create or replace function gestor.public_entry_attempts_cleanup(retention_seconds integer default 172800)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_retention interval := make_interval(
    secs => greatest(3600, least(coalesce(retention_seconds, 172800), 2592000))
  );
  v_deleted integer;
begin
  delete from gestor.public_entry_attempts
  where attempted_at < timezone('utc', now()) - v_retention;
  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

revoke all on function gestor.public_entry_attempts_cleanup(integer) from public, anon, authenticated;
grant execute on function gestor.public_entry_attempts_cleanup(integer) to service_role;

-- Autocadastro público, numa transação só: limite por IP, empresa pelo domínio,
-- módulo, teto da empresa, limite por telefone, vendedor da própria empresa e gravação do
-- interesse com o consentimento. Devolve só {status, onboardingId?}. Domínio
-- desconhecido, sem módulo ou de outro tipo dão a mesma resposta (UNAVAILABLE).
-- Exceção aceita: RATE_LIMITED pelo telefone ou pelo teto da empresa só sai num
-- domínio de autocadastro válido; os domínios já são públicos (tenant-runtime).
--
-- input: hostname, ipHash, phoneHash (hex de 64), ipLimit, phoneLimit, orgLimit,
-- windowSeconds, customerName, contactMasked, encryptedContact,
-- interestedProducts (array), offerCode, referralCode?, consent (objeto),
-- contactHash, requestId.
create or replace function gestor.public_onboarding_submit(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hostname text := lower(btrim(coalesce(input->>'hostname', '')));
  v_ip_hash text := coalesce(input->>'ipHash', '');
  v_phone_hash text := coalesce(input->>'phoneHash', '');
  v_ip_limit integer;
  v_phone_limit integer;
  v_org_limit integer;
  v_window interval;
  v_name text := btrim(coalesce(input->>'customerName', ''));
  v_products text[];
  v_referral text := nullif(btrim(coalesce(input->>'referralCode', '')), '');
  v_org uuid;
  v_matches integer;
  v_seller uuid;
  v_intent uuid;
begin
  if input is null or jsonb_typeof(input) <> 'object' then
    raise exception 'public_onboarding_invalid_input';
  end if;
  if v_ip_hash !~ '^[0-9a-f]{64}$' or v_phone_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'public_onboarding_invalid_input';
  end if;
  if v_hostname !~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$'
     or length(v_hostname) > 253 then
    raise exception 'public_onboarding_invalid_input';
  end if;
  if length(v_name) < 3 or length(v_name) > 160 then
    raise exception 'public_onboarding_invalid_input';
  end if;
  if jsonb_typeof(input->'interestedProducts') <> 'array'
     or jsonb_typeof(input->'consent') <> 'object'
     or coalesce(input->>'encryptedContact', '') = '' then
    raise exception 'public_onboarding_invalid_input';
  end if;
  select coalesce(array_agg(value), '{}') into v_products
  from jsonb_array_elements_text(input->'interestedProducts');
  if cardinality(v_products) = 0 then
    raise exception 'public_onboarding_invalid_input';
  end if;

  v_ip_limit := greatest(1, least(coalesce((input->>'ipLimit')::integer, 20), 1000));
  v_phone_limit := greatest(1, least(coalesce((input->>'phoneLimit')::integer, 3), 100));
  v_org_limit := greatest(1, least(coalesce((input->>'orgLimit')::integer, 200), 10000));
  v_window := make_interval(
    secs => greatest(60, least(coalesce((input->>'windowSeconds')::integer, 3600), 86400))
  );

  -- Limpeza em lote pequeno (a tabela não cresce sem limite mesmo sem agendador).
  delete from gestor.public_entry_attempts
  where id in (
    select a.id from gestor.public_entry_attempts a
    where a.attempted_at < timezone('utc', now()) - interval '2 days'
    order by a.attempted_at
    limit 200
  );

  -- 1. Limite por IP, para todas as empresas, antes de qualquer consulta.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('PUBLIC_ONBOARDING:IP:' || v_ip_hash, 0)
  );
  if (
    select count(*) from gestor.public_entry_attempts a
    where a.entry_point = 'PUBLIC_ONBOARDING'
      and a.subject_kind = 'IP'
      and a.subject_hash = v_ip_hash
      and a.attempted_at >= timezone('utc', now()) - v_window
  ) >= v_ip_limit then
    return jsonb_build_object('status', 'RATE_LIMITED');
  end if;

  -- 2. Empresa pelo domínio de autocadastro, com o módulo ligado.
  select count(*), (array_agg(t.organization_id))[1]
    into v_matches, v_org
  from gestor.platform_tenants t
  where t.status = 'ACTIVE'
    and exists (
      select 1
      from jsonb_array_elements(
        case when jsonb_typeof(t.config->'domains') = 'array' then t.config->'domains' else '[]'::jsonb end
      ) d
      where lower(d->>'hostname') = v_hostname
        and d->>'kind' = 'ONBOARDING'
    )
    and jsonb_typeof(t.config->'modules') = 'array'
    and (t.config->'modules') ? 'public_onboarding'
    and not exists (
      select 1 from gestor.tenant_module_entitlements e
      where e.tenant_id = t.id
        and e.module_code::text = 'public_onboarding'
        and not e.enabled
    );

  if v_matches <> 1 or v_org is null then
    insert into gestor.public_entry_attempts (organization_id, entry_point, subject_kind, subject_hash, outcome)
    values (null, 'PUBLIC_ONBOARDING', 'IP', v_ip_hash, 'UNAVAILABLE');
    return jsonb_build_object('status', 'UNAVAILABLE');
  end if;

  -- 3. Teto de cadastros aceitos da empresa na janela.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('PUBLIC_ONBOARDING:ORG:' || v_org::text, 0)
  );
  if (
    select count(*) from gestor.public_entry_attempts a
    where a.entry_point = 'PUBLIC_ONBOARDING'
      and a.subject_kind = 'PHONE'
      and a.organization_id = v_org
      and a.outcome = 'ACCEPTED'
      and a.attempted_at >= timezone('utc', now()) - v_window
  ) >= v_org_limit then
    return jsonb_build_object('status', 'RATE_LIMITED');
  end if;

  -- 4. Limite por telefone dentro da empresa.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('PUBLIC_ONBOARDING:PHONE:' || v_org::text || ':' || v_phone_hash, 0)
  );
  if (
    select count(*) from gestor.public_entry_attempts a
    where a.entry_point = 'PUBLIC_ONBOARDING'
      and a.subject_kind = 'PHONE'
      and a.organization_id = v_org
      and a.subject_hash = v_phone_hash
      and a.attempted_at >= timezone('utc', now()) - v_window
  ) >= v_phone_limit then
    return jsonb_build_object('status', 'RATE_LIMITED');
  end if;

  insert into gestor.public_entry_attempts (organization_id, entry_point, subject_kind, subject_hash, outcome)
  values
    (v_org, 'PUBLIC_ONBOARDING', 'IP', v_ip_hash, 'ACCEPTED'),
    (v_org, 'PUBLIC_ONBOARDING', 'PHONE', v_phone_hash, 'ACCEPTED');

  -- 5. Vendedor só da própria empresa; código desconhecido vira cadastro sem vendedor.
  if v_referral is not null then
    select s.id into v_seller
    from gestor.sellers s
    where s.organization_id = v_org
      and s.referral_code::text = v_referral
      and s.status = 'ACTIVE'
    limit 1;
  end if;

  insert into gestor.sales_intents (
    organization_id,
    seller_id,
    customer_name,
    customer_contact_masked,
    encrypted_customer_contact,
    interested_products,
    status,
    metadata
  )
  values (
    v_org,
    v_seller,
    v_name,
    nullif(input->>'contactMasked', ''),
    input->>'encryptedContact',
    v_products,
    'ONBOARDING_STARTED',
    jsonb_build_object(
      'offerCode', input->>'offerCode',
      'publicOnboarding', true,
      'requestId', input->>'requestId',
      'contactHash', input->>'contactHash',
      'consent', input->'consent'
    )
  )
  returning id into v_intent;

  return jsonb_build_object('status', 'CREATED', 'onboardingId', v_intent);
end;
$$;

revoke all on function gestor.public_onboarding_submit(jsonb) from public, anon, authenticated;
grant execute on function gestor.public_onboarding_submit(jsonb) to service_role;

commit;

reset search_path;
