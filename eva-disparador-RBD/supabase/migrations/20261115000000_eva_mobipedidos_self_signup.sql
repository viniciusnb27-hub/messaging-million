-- MobiPedidos: autocadastro do lojista (plano Free), pelo site do cardápio ou pelo WhatsApp da EVA.
--
-- Mesmo caminho da venda (20261110180200): a loja nasce por pedidos.mobipedidos_apply_eva_provision,
-- idempotente pelo request_id do cadastro, e o dono é um usuário que ESTE cadastro criou (marca em
-- app_metadata). Sem cobrança: a loja nasce no plano FREE, o padrão do restaurante.
--
-- * private.eva_mobipedidos_signups: um cadastro, do pedido até a loja. Obrigatórios: nome da loja,
--   CNPJ (dígito conferido, um cadastro vivo por CNPJ) e e-mail (o login). O resto é opcional.
-- * public.eva_mobipedidos_signup_reserve, _provision, _fail, _stale_user e _whatsapp_enabled: só
--   service_role, pelas Edges mobipedidos-self-signup (site) e process-message (WhatsApp).
--
-- Regras:
-- * O e-mail é provado antes da loja: a conta nasce sem e-mail confirmado (site: senha e e-mail de
--   confirmação; WhatsApp: convite por e-mail para criar a senha). A loja só nasce em _provision,
--   que exige email_confirmed_at, chamada pela Edge com o JWT do próprio usuário.
-- * Nenhum link de acesso vai ao WhatsApp: o chat só diz que o link foi para o e-mail.
-- * CNPJ já usado (cadastro vivo, loja instalada, configuração de loja ou assinatura viva) não abre
--   outro: a recusa é genérica, sem dizer de quem é. Cadastro não confirmado em 48 h expira e libera
--   o CNPJ. Contestação de CNPJ: docs/mobipedidos/autocadastro-lojista.md.
-- * E-mail que já tem conta não vira dono: o cadastro fica FAILED e o CNPJ volta a ficar livre.
-- * A senha nunca passa pelo banco, pelo log nem pelo WhatsApp.
-- * Limites por IP, telefone, CNPJ e e-mail na Edge (consume_public_simulator_rate_limit) e um teto
--   global por hora aqui, que só conta cadastros vivos (falha não trava o cadastro legítimo).
--
-- Flags (nascem DESLIGADAS):
-- * eva.mobipedidos_self_signup: abre o cadastro (site e WhatsApp). Padrão global.
-- * eva.mobipedidos_self_signup_whatsapp: por empresa, o agente da EVA oferece o cadastro no chat.
-- dono: Diretoria (Ederson) liga as duas flags com a coordenação, depois da revisão de segurança.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para papel de API; as funções
-- checam auth.role() = service_role, leem auth.users e chamam pedidos.mobipedidos_apply_eva_provision
-- (service_role). search_path vazio.
-- Rollback: forward-fix (flag desligada fecha o cadastro; as linhas ficam como trilha).
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.mobipedidos_self_signup', false), ('eva.mobipedidos_self_signup_whatsapp', false)
on conflict (flag_key) do nothing;

create table private.eva_mobipedidos_signups (
  id uuid primary key default gen_random_uuid(),
  channel text not null check (channel in ('SITE', 'WHATSAPP')),
  status text not null default 'RESERVED' check (status in ('RESERVED', 'PROVISIONED', 'FAILED')),
  cnpj text not null check (private.eva_patient_company_cnpj_valid(cnpj)),
  store_name text not null check (length(btrim(store_name)) between 2 and 120),
  owner_name text check (owner_name is null or length(btrim(owner_name)) between 2 and 120),
  legal_name text check (legal_name is null or length(btrim(legal_name)) between 2 and 200),
  email text not null check (length(email) <= 320 and email = lower(email)
    and email ~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  phone text check (phone is null or phone ~ '^[0-9]{10,13}$'),
  empresa_id uuid references public.crm_empresas(id) on delete set null,
  conversation_id uuid,
  consent jsonb not null check (jsonb_typeof(consent) = 'object'),
  admin_user_id uuid references auth.users(id) on delete set null,
  restaurant_id uuid references pedidos.restaurants(id) on delete restrict,
  customer_unit_id uuid not null default gen_random_uuid(),
  entitlement_ref uuid not null default gen_random_uuid(),
  provision_request_id uuid not null default gen_random_uuid(),
  error_code text check (error_code is null or error_code ~ '^[a-z0-9_]{1,60}$'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (status <> 'PROVISIONED' or (admin_user_id is not null and restaurant_id is not null))
);
-- Um cadastro vivo por CNPJ; o que falhou ou expirou libera o CNPJ.
create unique index eva_mobipedidos_signups_cnpj_live_idx
  on private.eva_mobipedidos_signups (cnpj) where status <> 'FAILED';
create index eva_mobipedidos_signups_created_idx on private.eva_mobipedidos_signups (created_at desc);
create index eva_mobipedidos_signups_email_idx on private.eva_mobipedidos_signups (email);
create index eva_mobipedidos_signups_empresa_idx
  on private.eva_mobipedidos_signups (empresa_id) where empresa_id is not null;
create index eva_mobipedidos_signups_admin_idx
  on private.eva_mobipedidos_signups (admin_user_id) where admin_user_id is not null;
create index eva_mobipedidos_signups_restaurant_idx
  on private.eva_mobipedidos_signups (restaurant_id) where restaurant_id is not null;

alter table private.eva_mobipedidos_signups enable row level security;
revoke all on private.eva_mobipedidos_signups from public, anon, authenticated, service_role;
create policy eva_mobipedidos_signups_service_only on private.eva_mobipedidos_signups
  for all to service_role using (true) with check (true);

-- Abre o cadastro. Site: só a flag global. WhatsApp: a global e a da empresa da conversa.
-- SECURITY DEFINER (justificativa): lê as tabelas de flag, que nenhum papel de API alcança; sem GRANT.
create function private.eva_mobipedidos_signup_open(p_channel text, p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.eva_feature_flag_defaults d
                 where d.flag_key = 'eva.mobipedidos_self_signup' and d.enabled)
    and (p_channel = 'SITE'
      or (p_channel = 'WHATSAPP' and p_empresa_id is not null
          and private.eva_patient_plan_flag(p_empresa_id, 'eva.mobipedidos_self_signup_whatsapp')));
$$;
revoke all on function private.eva_mobipedidos_signup_open(text, uuid) from public, anon, authenticated, service_role;

-- O WhatsApp pergunta antes de oferecer o cadastro no chat.
-- SECURITY DEFINER (justificativa): lê as flags pela função privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_whatsapp_enabled(p_empresa_id uuid)
returns boolean language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  return private.eva_mobipedidos_signup_open('WHATSAPP', p_empresa_id);
end; $$;
revoke all on function public.eva_mobipedidos_signup_whatsapp_enabled(uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_whatsapp_enabled(uuid) to service_role;

-- Reserva o CNPJ e devolve o id do cadastro. Status: RESERVED, PENDING (mesmo CNPJ e e-mail ainda
-- sem confirmar: reenviar o e-mail), DISABLED, DUPLICATE ou RATE_LIMITED.
-- SECURITY DEFINER (justificativa): grava tabela privada e lê pedidos.eva_installations,
-- pedidos.store_settings e as assinaturas privadas para não duplicar empresa; EXECUTE só service_role
-- e checa auth.role().
create function public.eva_mobipedidos_signup_reserve(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c_keys constant text[] := array['channel', 'cnpj', 'storeName', 'ownerName', 'legalName', 'email',
    'phone', 'empresaId', 'conversationId', 'consent', 'hourlyLimit'];
  v_channel text; v_cnpj text; v_email text; v_empresa uuid; v_conversation uuid; v_limit integer;
  v_id uuid; v_live private.eva_mobipedidos_signups;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if jsonb_typeof(p_input) is distinct from 'object'
    or exists (select 1 from jsonb_object_keys(p_input) k where k <> all (c_keys))
    or coalesce(p_input ->> 'channel', '') not in ('SITE', 'WHATSAPP')
    or jsonb_typeof(p_input -> 'consent') is distinct from 'object'
    or coalesce(p_input ->> 'empresaId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_input ->> 'conversationId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-f]{8}-([0-9a-f]{4}-){3}[0-9a-f]{12}$'
    or coalesce(p_input ->> 'hourlyLimit', '200') !~ '^[0-9]{1,5}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  v_channel := p_input ->> 'channel';
  v_empresa := (p_input ->> 'empresaId')::uuid;
  v_conversation := (p_input ->> 'conversationId')::uuid;
  if not private.eva_mobipedidos_signup_open(v_channel, v_empresa) then
    return jsonb_build_object('status', 'DISABLED'); end if;

  v_cnpj := upper(regexp_replace(coalesce(p_input ->> 'cnpj', ''), '[.\-/[:space:]]', '', 'g'));
  v_email := lower(btrim(coalesce(p_input ->> 'email', '')));
  if not private.eva_patient_company_cnpj_valid(v_cnpj)
    or length(btrim(coalesce(p_input ->> 'storeName', ''))) not between 2 and 120
    or length(v_email) > 320 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
    or (p_input ? 'ownerName' and length(btrim(coalesce(p_input ->> 'ownerName', ''))) not between 2 and 120)
    or (p_input ? 'legalName' and length(btrim(coalesce(p_input ->> 'legalName', ''))) not between 2 and 200)
    or (p_input ? 'phone' and coalesce(p_input ->> 'phone', '') !~ '^[0-9]{10,13}$') then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('eva-mobipedidos-signup', 0));
  -- Sem confirmar o e-mail em 48 h, o cadastro expira e o CNPJ volta a ficar livre.
  update private.eva_mobipedidos_signups
  set status = 'FAILED', error_code = 'expired', updated_at = now()
  where status = 'RESERVED' and created_at < now() - interval '48 hours';

  select * into v_live from private.eva_mobipedidos_signups s
  where s.cnpj = v_cnpj and s.status <> 'FAILED';
  if v_live.id is not null then
    -- A mesma pessoa pedindo de novo antes de confirmar: reenvia o e-mail, sem abrir outro cadastro.
    if v_live.status = 'RESERVED' and v_live.email = v_email and v_live.channel = v_channel then
      return jsonb_build_object('status', 'PENDING', 'signupId', v_live.id); end if;
    return jsonb_build_object('status', 'DUPLICATE');
  end if;
  if exists (select 1 from pedidos.eva_installations i
             where i.metadata ->> 'cnpj' = v_cnpj and i.status <> 'revoked')
    -- pedidos.restaurants não tem coluna de CNPJ: o documento da loja fica na configuração.
    or exists (select 1 from pedidos.store_settings st
               where upper(regexp_replace(coalesce(st.config ->> 'cnpj', ''), '[.\-/[:space:]]', '', 'g')) = v_cnpj)
    or exists (select 1 from private.eva_product_subscriptions s
               where s.customer_document = v_cnpj and s.status not in ('FAILED', 'CANCELLED')) then
    return jsonb_build_object('status', 'DUPLICATE');
  end if;

  -- Teto global: um robô que troca de IP a cada pedido ainda para aqui. Falha não conta, para não
  -- deixar ninguém travar o cadastro legítimo com pedidos ruins.
  v_limit := greatest(1, least((coalesce(p_input ->> 'hourlyLimit', '200'))::integer, 5000));
  if (select count(*) from private.eva_mobipedidos_signups s
      where s.created_at > now() - interval '1 hour' and s.status in ('RESERVED', 'PROVISIONED')) >= v_limit then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;

  insert into private.eva_mobipedidos_signups (channel, cnpj, store_name, owner_name, legal_name, email,
    phone, empresa_id, conversation_id, consent)
  values (v_channel, v_cnpj, btrim(p_input ->> 'storeName'), nullif(btrim(coalesce(p_input ->> 'ownerName', '')), ''),
    nullif(btrim(coalesce(p_input ->> 'legalName', '')), ''), v_email, nullif(p_input ->> 'phone', ''),
    v_empresa, v_conversation, p_input -> 'consent')
  returning id into v_id;
  return jsonb_build_object('status', 'RESERVED', 'signupId', v_id);
exception when unique_violation then
  return jsonb_build_object('status', 'DUPLICATE');
end; $$;
revoke all on function public.eva_mobipedidos_signup_reserve(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_reserve(jsonb) to service_role;

-- A loja nasce aqui, para o usuário que ESTE cadastro criou e que já confirmou o e-mail.
-- O request_id torna a repetição segura.
-- SECURITY DEFINER (justificativa): lê auth.users, grava profiles e tabela privada e chama
-- pedidos.mobipedidos_apply_eva_provision; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_provision(p_signup_id uuid, p_user_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups; v_user uuid; v_receipt jsonb; v_restaurant uuid; v_name text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status = 'FAILED' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  if v.status = 'PROVISIONED' then
    if v.admin_user_id is distinct from p_user_id then
      raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
    return jsonb_build_object('status', 'PROVISIONED', 'restaurantId', v.restaurant_id,
      'storeSlug', (select r.slug from pedidos.restaurants r where r.id = v.restaurant_id));
  end if;
  -- Usuário de fora nunca entra: só o que carrega a marca deste cadastro, com o mesmo e-mail e com
  -- o e-mail já confirmado (prova de que a pessoa é dona dele).
  select u.id into v_user from auth.users u
  where u.id = p_user_id and lower(u.email) = v.email and u.email_confirmed_at is not null
    and u.raw_app_meta_data ->> 'eva_mobipedidos_signup' = v.id::text;
  if v_user is null then raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  v_name := coalesce(v.owner_name, v.store_name);
  -- O provisionamento exige perfil ativo. Perfil não dá papel nenhum na EVA: só a loja.
  insert into public.profiles (id, name, email, active)
  values (v_user, left(v_name, 120), v.email, true)
  on conflict (id) do nothing;
  v_receipt := pedidos.mobipedidos_apply_eva_provision(jsonb_strip_nulls(jsonb_build_object(
    'request_id', v.provision_request_id,
    'idempotency_key', 'eva-mobipedidos-signup:' || v.id,
    'customer_id', v.id,
    'customer_unit_id', v.customer_unit_id,
    'subscription_id', v.entitlement_ref,
    'offer_code', 'MOBIPEDIDOS_LIVRE_2026',
    'action', 'provision',
    'display_name', v.store_name,
    'legal_name', v.legal_name,
    -- O provisionamento ainda só aceita CNPJ numérico; o alfanumérico fica guardado aqui.
    'cnpj', case when v.cnpj ~ '^[0-9]{14}$' then v.cnpj end,
    'admin', jsonb_build_object('eva_user_id', v_user, 'name', left(v_name, 120), 'email', v.email))));
  v_restaurant := (v_receipt ->> 'restaurant_id')::uuid;
  update private.eva_mobipedidos_signups
  set status = 'PROVISIONED', admin_user_id = v_user, restaurant_id = v_restaurant, error_code = null,
      updated_at = now()
  where id = v.id;
  return jsonb_build_object('status', 'PROVISIONED', 'restaurantId', v_restaurant,
    'storeSlug', v_receipt ->> 'store_slug');
end; $$;
revoke all on function public.eva_mobipedidos_signup_provision(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_provision(uuid, uuid) to service_role;

-- O usuário não nasceu (e-mail com conta) ou o e-mail não saiu: libera o CNPJ e guarda o motivo.
-- SECURITY DEFINER (justificativa): grava tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_fail(p_signup_id uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  if auth.role() is distinct from 'service_role' or coalesce(p_code, '') !~ '^[a-z0-9_]{1,60}$' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  update private.eva_mobipedidos_signups
  set status = 'FAILED', error_code = p_code, updated_at = now()
  where id = p_signup_id and status = 'RESERVED'
  returning status into v_status;
  if v_status is null then raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  return jsonb_build_object('status', v_status);
end; $$;
revoke all on function public.eva_mobipedidos_signup_fail(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_fail(uuid, text) to service_role;

-- Conta que um cadastro morto (falhou ou expirou) deixou para trás: nunca confirmou o e-mail, nunca
-- entrou e só carrega a marca desse cadastro. A Edge pode apagá-la para a mesma pessoa tentar de novo.
-- Qualquer outra conta (confirmada, usada ou sem a marca) nunca sai daqui.
-- SECURITY DEFINER (justificativa): lê auth.users e a tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_stale_user(p_email text)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  select u.id into v_user from auth.users u
  join private.eva_mobipedidos_signups s on s.id::text = u.raw_app_meta_data ->> 'eva_mobipedidos_signup'
  where lower(u.email) = lower(btrim(coalesce(p_email, ''))) and u.email_confirmed_at is null
    and u.last_sign_in_at is null and s.status = 'FAILED' and s.email = lower(u.email)
    and not exists (select 1 from public.profiles p where p.id = u.id)
  limit 1;
  return v_user;
end; $$;
revoke all on function public.eva_mobipedidos_signup_stale_user(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_stale_user(text) to service_role;

notify pgrst, 'reload schema';
commit;
