-- Seed da homologação EVA, parte 00: trava de ambiente e funções auxiliares.
--
-- Roda sempre primeiro, na mesma transação das outras partes (o runner usa
-- `psql --single-transaction`). Se qualquer checagem falhar, nada é gravado.
--
-- Trava em duas camadas:
--   1. O runner (scripts/homolog/seed-homolog.sh) recusa a URL de produção e só
--      aceita o project ref de homologação ou um banco local.
--   2. Aqui no banco: o ref pedido pelo runner precisa bater com o marcador
--      gravado uma única vez no Vault do projeto de homologação. A produção
--      nunca recebe esse marcador, então o seed não grava nada lá mesmo que
--      alguém troque a URL.

do $trava$
declare
  v_target text := nullif(current_setting('eva_homolog.target_ref', true), '');
  v_marker text;
begin
  if v_target is null then
    raise exception 'TRAVA_HOMOLOG: eva_homolog.target_ref não foi definido pelo runner';
  end if;
  if v_target = 'cuzhggjtfamlhdvbzafj' then
    raise exception 'TRAVA_HOMOLOG: o seed nunca roda no banco de produção (cuzhggjtfamlhdvbzafj)';
  end if;
  if to_regclass('vault.secrets') is null then
    raise exception 'TRAVA_HOMOLOG: vault.secrets não existe; banco sem marcador de homologação';
  end if;
  select s.description into v_marker
  from vault.secrets s
  where s.name = 'eva_environment_marker';
  if v_marker is distinct from 'eva-homolog:' || v_target then
    raise exception 'TRAVA_HOMOLOG: marcador eva_environment_marker ausente ou diferente (esperado eva-homolog:%)', v_target;
  end if;
  if nullif(current_setting('eva_homolog.seed_password', true), '') is null
     or length(current_setting('eva_homolog.seed_password', true)) < 12 then
    raise exception 'TRAVA_HOMOLOG: senha de teste ausente ou com menos de 12 caracteres';
  end if;
end
$trava$;

-- As funções abaixo vivem em pg_temp: somem no fim da sessão e não deixam
-- nada no schema do banco.

-- UUID fixo e reconhecível: e7a0DDDD-0000-4000-8000-NNNNNNNNNNNN.
-- DDDD = domínio (0001 empresas, 0002 usuários, ...), N = sequência.
create or replace function pg_temp.hid(p_domain integer, p_n integer)
returns uuid
language sql
immutable
as $$
  select format('e7a0%s-0000-4000-8000-%s', lpad(p_domain::text, 4, '0'), lpad(p_n::text, 12, '0'))::uuid
$$;

-- Empresa MobiMedical. O id e o slug são os mesmos da produção porque RPCs e
-- Edge Functions usam esse id fixo (ex.: asaas-payment-inbox-worker). Só o
-- identificador é igual: os dados são todos fictícios.
create or replace function pg_temp.empresa_mm()
returns uuid
language sql
immutable
as $$
  select '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
$$;

-- CPF fictício com dígitos verificadores válidos. Base 900.xxx.xxx: nunca
-- reutiliza CPF real conhecido; serve só para passar na validação.
create or replace function pg_temp.cpf(p_n integer)
returns text
language plpgsql
immutable
as $$
declare
  v_base text := '900' || lpad(p_n::text, 6, '0');
  v_sum integer;
  v_d1 integer;
  v_d2 integer;
begin
  v_sum := 0;
  for i in 1..9 loop
    v_sum := v_sum + substr(v_base, i, 1)::integer * (11 - i);
  end loop;
  v_d1 := (v_sum * 10) % 11;
  if v_d1 = 10 then v_d1 := 0; end if;
  v_sum := 0;
  for i in 1..9 loop
    v_sum := v_sum + substr(v_base, i, 1)::integer * (12 - i);
  end loop;
  v_sum := v_sum + v_d1 * 2;
  v_d2 := (v_sum * 10) % 11;
  if v_d2 = 10 then v_d2 := 0; end if;
  return v_base || v_d1::text || v_d2::text;
end;
$$;

-- CNPJ fictício com dígitos verificadores válidos. Raiz 90.xxx.xxx/0001.
create or replace function pg_temp.cnpj(p_n integer)
returns text
language plpgsql
immutable
as $$
declare
  v_base text := '90' || lpad(p_n::text, 6, '0') || '0001';
  v_w1 integer[] := array[5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];
  v_w2 integer[] := array[6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2];
  v_sum integer;
  v_d1 integer;
  v_d2 integer;
begin
  v_sum := 0;
  for i in 1..12 loop
    v_sum := v_sum + substr(v_base, i, 1)::integer * v_w1[i];
  end loop;
  v_d1 := case when v_sum % 11 < 2 then 0 else 11 - v_sum % 11 end;
  v_base := v_base || v_d1::text;
  v_sum := 0;
  for i in 1..13 loop
    v_sum := v_sum + substr(v_base, i, 1)::integer * v_w2[i];
  end loop;
  v_d2 := case when v_sum % 11 < 2 then 0 else 11 - v_sum % 11 end;
  return v_base || v_d2::text;
end;
$$;

-- Celular de teste: 55 + DDD 41 + 9 0000 NNNN. WhatsApp fica desligado na
-- homologação; o formato só precisa passar na validação 55+DDD+9.
create or replace function pg_temp.fone(p_n integer)
returns text
language sql
immutable
as $$
  select '55419' || '0000' || lpad(p_n::text, 4, '0')
$$;

-- Usuário de login por e-mail e senha (GoTrue). Campos de token vazios em vez
-- de nulos: o GoTrue falha ao ler nulos nessas colunas.
create or replace function pg_temp.usuario(p_id uuid, p_email text, p_nome text, p_fone text default null)
returns uuid
language plpgsql
as $$
begin
  insert into auth.users (
    instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
    phone, phone_confirmed_at,
    raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
    confirmation_token, recovery_token, email_change_token_new, email_change
  ) values (
    '00000000-0000-0000-0000-000000000000', p_id, 'authenticated', 'authenticated', p_email,
    extensions.crypt(current_setting('eva_homolog.seed_password'), extensions.gen_salt('bf')), now(),
    p_fone, case when p_fone is null then null else now() end,
    '{"provider":"email","providers":["email"],"eva_homolog_seed":true}'::jsonb,
    jsonb_build_object('name', p_nome), now(), now(),
    '', '', '', ''
  )
  on conflict (id) do update
    set email = excluded.email,
        encrypted_password = excluded.encrypted_password,
        phone = excluded.phone,
        updated_at = now();

  insert into auth.identities (provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  values (
    p_id::text, p_id,
    jsonb_build_object('sub', p_id::text, 'email', p_email, 'email_verified', true),
    'email', now(), now(), now()
  )
  on conflict (provider_id, provider) do nothing;

  insert into public.profiles (id, name, email, active)
  values (p_id, p_nome, p_email, true)
  on conflict (id) do update set name = excluded.name, email = excluded.email;
  return p_id;
end;
$$;

-- As partes seguintes rodam como serviço (mesmo papel das Edge Functions).
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true);
