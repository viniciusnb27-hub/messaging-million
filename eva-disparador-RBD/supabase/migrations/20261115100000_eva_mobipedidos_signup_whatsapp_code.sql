-- MobiPedidos, autocadastro (2ª leva): o mesmo fluxo da EVA para a senha e o WhatsApp validado.
--
-- Pedido do dono: "auto cadastro vamos fazer o mesmo fluxo da eva e validar o numero de whats".
--
-- * Senha: igual ao convite da EVA (admin-create-user, inviteUserByEmail). Ninguém escolhe senha
--   antes de provar o e-mail: a conta nasce por convite e a senha é criada pelo link do e-mail
--   (/reset-password). Fecha a ressalva da senha escolhida no formulário do site.
-- * WhatsApp obrigatório no site: código de 6 dígitos pelo chip de OTP da EVA (a mesma rota do
--   cadastro do paciente, private.eva_patient_self_registration_active_route), guardado só em
--   HMAC, válido por 10 minutos, no máximo 5 tentativas POR CADASTRO (o reenvio não zera; na 5ª o
--   cadastro cai e o CNPJ fica livre), 3 envios com 60 s de intervalo, no máximo 6 códigos por número
--   em 24 h, mais os limites por número e IP na Edge. Cadastro sem número validado em 30 minutos
--   expira e libera o CNPJ. Sem número validado a loja não nasce. No canal WhatsApp, a própria
--   conversa prova o número.
-- * Grupo de chips: o código conta como 'otp' na cota do chip (eva_chip_pool_outbox_kind).
-- * vincular (franquia): conta com e-mail não confirmado não é vinculada. Antes, o convite de
--   supervisor achava qualquer conta pelo e-mail, mesmo uma conta plantada e nunca confirmada.
--
-- Flag nova (nasce DESLIGADA): eva.mobipedidos_self_signup_phone_code. Sem ela o site fica fechado
-- (o número é obrigatório). O cadastro pelo chat segue nas flags da 1ª leva.
-- dono: Diretoria (Ederson) liga a flag com a coordenação, depois de configurar o chip de OTP.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para papel de API; as funções
-- checam auth.role() = service_role (ou o ator recebido da edge, no convite da franquia), leem
-- auth.users e a rota de chip privada. search_path vazio.
-- Rollback: forward-fix (flag desligada fecha o site; as colunas novas ficam vazias).
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.mobipedidos_self_signup_phone_code', false)
on conflict (flag_key) do nothing;

alter table private.eva_mobipedidos_signups
  add column phone_verified_at timestamptz,
  add column phone_code_hash text check (phone_code_hash is null or phone_code_hash ~ '^[0-9a-f]{64}$'),
  add column phone_code_expires_at timestamptz,
  add column phone_code_attempts integer not null default 0 check (phone_code_attempts between 0 and 5),
  add column phone_code_sends integer not null default 0 check (phone_code_sends between 0 and 3),
  add column phone_code_sent_at timestamptz;

-- O envio do código entra na mesma trilha de entrega das outras mensagens.
alter table public.message_delivery_outbox drop constraint message_delivery_outbox_source_check;
alter table public.message_delivery_outbox add constraint message_delivery_outbox_source_check check (source = any (array[
  'agent','followup','appointment_reminder','transfer','clinic_activation','seller_distribution','manual',
  'clinic_first_access_otp','clinic_self_registration_otp','patient_auth_security_notice',
  'mobipedidos_signup_otp']::text[])) not valid;

-- Site: flag global e a do código. WhatsApp: global e a da empresa da conversa.
-- SECURITY DEFINER (justificativa): lê as tabelas de flag, que nenhum papel de API alcança; sem GRANT.
create or replace function private.eva_mobipedidos_signup_open(p_channel text, p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from private.eva_feature_flag_defaults d
                 where d.flag_key = 'eva.mobipedidos_self_signup' and d.enabled)
    and ((p_channel = 'SITE' and exists (select 1 from private.eva_feature_flag_defaults d
                 where d.flag_key = 'eva.mobipedidos_self_signup_phone_code' and d.enabled))
      or (p_channel = 'WHATSAPP' and p_empresa_id is not null
          and private.eva_patient_plan_flag(p_empresa_id, 'eva.mobipedidos_self_signup_whatsapp')));
$$;
revoke all on function private.eva_mobipedidos_signup_open(text, uuid) from public, anon, authenticated, service_role;

-- Reserva o CNPJ. Status: RESERVED, PENDING (mesmo CNPJ, e-mail, canal e número ainda sem confirmar:
-- phoneVerified diz se falta o código ou só o e-mail), DISABLED, DUPLICATE ou RATE_LIMITED.
-- O número é obrigatório nos dois canais; no WhatsApp ele já nasce validado (a conversa prova).
-- SECURITY DEFINER (justificativa): grava tabela privada e lê pedidos.eva_installations,
-- pedidos.store_settings e as assinaturas privadas para não duplicar empresa; EXECUTE só service_role
-- e checa auth.role().
create or replace function public.eva_mobipedidos_signup_reserve(p_input jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c_keys constant text[] := array['channel', 'cnpj', 'storeName', 'ownerName', 'legalName', 'email',
    'phone', 'empresaId', 'conversationId', 'consent', 'hourlyLimit'];
  v_channel text; v_cnpj text; v_email text; v_phone text; v_empresa uuid; v_conversation uuid;
  v_limit integer; v_id uuid; v_live private.eva_mobipedidos_signups;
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
  v_phone := coalesce(p_input ->> 'phone', '');
  if not private.eva_patient_company_cnpj_valid(v_cnpj)
    or length(btrim(coalesce(p_input ->> 'storeName', ''))) not between 2 and 120
    or length(v_email) > 320 or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
    or (p_input ? 'ownerName' and length(btrim(coalesce(p_input ->> 'ownerName', ''))) not between 2 and 120)
    or (p_input ? 'legalName' and length(btrim(coalesce(p_input ->> 'legalName', ''))) not between 2 and 200)
    or v_phone !~ '^[0-9]{10,13}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('eva-mobipedidos-signup', 0));
  -- Sem o número validado em 30 minutos, ou sem confirmar o e-mail em 48 h, o cadastro expira e o
  -- CNPJ volta a ficar livre.
  update private.eva_mobipedidos_signups
  set status = 'FAILED', error_code = 'expired', updated_at = now()
  where status = 'RESERVED'
    and (created_at < now() - interval '48 hours'
      or (phone_verified_at is null and created_at < now() - interval '30 minutes'));

  select * into v_live from private.eva_mobipedidos_signups s
  where s.cnpj = v_cnpj and s.status <> 'FAILED';
  if v_live.id is not null then
    -- A mesma pessoa pedindo de novo antes de confirmar: reenvia o código ou o e-mail.
    if v_live.status = 'RESERVED' and v_live.email = v_email and v_live.channel = v_channel
      and v_live.phone is not distinct from v_phone then
      return jsonb_build_object('status', 'PENDING', 'signupId', v_live.id,
        'phoneVerified', v_live.phone_verified_at is not null); end if;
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

  -- Teto global por hora: só cadastros vivos contam (falha não trava o cadastro legítimo).
  v_limit := greatest(1, least((coalesce(p_input ->> 'hourlyLimit', '200'))::integer, 5000));
  if (select count(*) from private.eva_mobipedidos_signups s
      where s.created_at > now() - interval '1 hour' and s.status in ('RESERVED', 'PROVISIONED')) >= v_limit then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;

  insert into private.eva_mobipedidos_signups (channel, cnpj, store_name, owner_name, legal_name, email,
    phone, empresa_id, conversation_id, consent, phone_verified_at)
  values (v_channel, v_cnpj, btrim(p_input ->> 'storeName'), nullif(btrim(coalesce(p_input ->> 'ownerName', '')), ''),
    nullif(btrim(coalesce(p_input ->> 'legalName', '')), ''), v_email, v_phone,
    v_empresa, v_conversation, p_input -> 'consent',
    case when v_channel = 'WHATSAPP' then now() end)
  returning id into v_id;
  return jsonb_build_object('status', 'RESERVED', 'signupId', v_id,
    'phoneVerified', v_channel = 'WHATSAPP');
exception when unique_violation then
  return jsonb_build_object('status', 'DUPLICATE');
end; $$;
revoke all on function public.eva_mobipedidos_signup_reserve(jsonb) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_reserve(jsonb) to service_role;

-- Prepara o envio do código: grava o HMAC (a Edge gera o código e nunca o manda ao banco) e devolve
-- o chip de OTP. Status: READY, RATE_LIMITED (3 envios por cadastro, 60 s entre eles, 6 por número
-- em 24 h), NO_ROUTE, DISABLED ou INVALID (cadastro inexistente, vencido, já validado ou fora do site).
-- O reenvio NÃO zera as tentativas: são no máximo 5 palpites por cadastro.
-- SECURITY DEFINER (justificativa): grava tabela privada e lê a rota de chip privada; EXECUTE só
-- service_role e checa auth.role().
create function public.eva_mobipedidos_signup_phone_code_issue(p_signup_id uuid, p_code_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups; v_route record;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_code_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  if not private.eva_mobipedidos_signup_open('SITE', null) then
    return jsonb_build_object('status', 'DISABLED'); end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status <> 'RESERVED' or v.channel <> 'SITE' or v.phone_verified_at is not null
    or v.created_at < now() - interval '30 minutes' then
    return jsonb_build_object('status', 'INVALID'); end if;
  if v.phone_code_sends >= 3 or v.phone_code_sent_at > now() - interval '60 seconds' then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;
  -- Teto diário por número, somando todos os cadastros: ninguém usa o chip para inundar um número.
  if (select coalesce(sum(s.phone_code_sends), 0) from private.eva_mobipedidos_signups s
      where s.phone = v.phone and s.phone_code_sent_at > now() - interval '24 hours') >= 6 then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;
  select r.device_id, r.empresa_id, r.instance_name, r.api_url into v_route from private.eva_patient_self_registration_active_route() r limit 1;
  if v_route.device_id is null then return jsonb_build_object('status', 'NO_ROUTE'); end if;
  update private.eva_mobipedidos_signups
  set phone_code_hash = p_code_hash, phone_code_expires_at = now() + interval '10 minutes',
      phone_code_sends = phone_code_sends + 1, phone_code_sent_at = now(),
      updated_at = now()
  where id = v.id;
  return jsonb_build_object('status', 'READY', 'deviceId', v_route.device_id,
    'instanceName', v_route.instance_name, 'apiUrl', v_route.api_url, 'phone', v.phone,
    'generation', v.phone_code_sends + 1);
end; $$;
revoke all on function public.eva_mobipedidos_signup_phone_code_issue(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_phone_code_issue(uuid, text) to service_role;

-- Confere o código. Status: VERIFIED (com e-mail e nome para o convite), INVALID (com as tentativas
-- que restam), EXPIRED ou LOCKED (5ª falha: o cadastro cai e o CNPJ fica livre).
-- SECURITY DEFINER (justificativa): grava tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_phone_code_verify(p_signup_id uuid, p_code_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_code_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status <> 'RESERVED' or v.channel <> 'SITE' or v.phone_code_hash is null then
    return jsonb_build_object('status', 'INVALID', 'remaining', 0); end if;
  if v.phone_verified_at is not null then
    return jsonb_build_object('status', 'VERIFIED', 'email', v.email, 'name', coalesce(v.owner_name, v.store_name)); end if;
  if v.phone_code_expires_at <= now() then
    update private.eva_mobipedidos_signups set phone_code_hash = null, updated_at = now() where id = v.id;
    return jsonb_build_object('status', 'EXPIRED'); end if;
  if v.phone_code_hash = p_code_hash then
    update private.eva_mobipedidos_signups
    set phone_verified_at = now(), phone_code_hash = null, phone_code_expires_at = null, updated_at = now()
    where id = v.id;
    return jsonb_build_object('status', 'VERIFIED', 'email', v.email, 'name', coalesce(v.owner_name, v.store_name));
  end if;
  if v.phone_code_attempts + 1 >= 5 then
    update private.eva_mobipedidos_signups
    set phone_code_attempts = 5, phone_code_hash = null, status = 'FAILED', error_code = 'phone_code_locked',
        updated_at = now()
    where id = v.id;
    return jsonb_build_object('status', 'LOCKED');
  end if;
  update private.eva_mobipedidos_signups set phone_code_attempts = phone_code_attempts + 1, updated_at = now()
  where id = v.id;
  return jsonb_build_object('status', 'INVALID', 'remaining', 4 - v.phone_code_attempts);
end; $$;
revoke all on function public.eva_mobipedidos_signup_phone_code_verify(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_phone_code_verify(uuid, text) to service_role;

-- A loja nasce aqui, para o usuário que ESTE cadastro criou, com o e-mail confirmado E o número de
-- WhatsApp validado. O request_id torna a repetição segura.
-- SECURITY DEFINER (justificativa): lê auth.users, grava profiles e tabela privada e chama
-- pedidos.mobipedidos_apply_eva_provision; EXECUTE só service_role e checa auth.role().
create or replace function public.eva_mobipedidos_signup_provision(p_signup_id uuid, p_user_id uuid)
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
  -- Sem o número de WhatsApp validado, a loja não nasce.
  if v.phone_verified_at is null then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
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

-- Grupo de chips (20261023130200): o código do autocadastro entra na cota de OTP, não na de resposta.
create or replace function private.eva_chip_pool_outbox_kind(p_source text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_source in ('clinic_first_access_otp', 'clinic_self_registration_otp', 'patient_auth_security_notice',
                      'mobipedidos_signup_otp')
      then 'otp'
    else 'reply'
  end;
$$;
revoke all on function private.eva_chip_pool_outbox_kind(text) from public, anon, authenticated;
grant execute on function private.eva_chip_pool_outbox_kind(text) to service_role;

-- Convite de supervisor (versão do servidor, 20261031260200): mesma decisão, mas só vincula conta
-- com o e-mail confirmado. Conta nunca confirmada pode ter sido criada por qualquer um com o e-mail
-- de outra pessoa; vinculá-la daria acesso à equipe a quem a plantou.
-- SECURITY DEFINER (justificativa): lê auth.users, profiles e as unidades privadas com o ator
-- recebido da edge; EXECUTE só service_role (como na 260200).
create or replace function public.eva_franquia_supervisor_convite_preparar(
  p_empresa_id uuid, p_business_unit_id uuid, p_email text, p_actor_user_id uuid
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_actor uuid; v_unit_id uuid; v_unit private.eva_business_units; v_user uuid;
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_now jsonb := jsonb_build_object('dbNowMs', floor(extract(epoch from now()) * 1000)::bigint);
begin
  select a.actor, a.unit_id into v_actor, v_unit_id
    from private.eva_franquia_supervisor_ator_de(p_empresa_id, p_business_unit_id, p_actor_user_id) a;
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(v_email) > 254 then
    raise exception 'franquia_cadastro_incompleto' using errcode = '22023';
  end if;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  if v_unit.source_commercial_team_id is null then
    raise exception 'franquia_sem_equipe' using errcode = '22023';
  end if;
  select u.id into v_user from auth.users u where lower(u.email) = v_email limit 1;
  if v_user is null then
    select p.id into v_user from public.profiles p where lower(p.email) = v_email limit 1;
  end if;
  if v_user is null then
    return jsonb_build_object('acao', 'criar', 'externalEffects', false) || v_now;
  end if;
  if exists(select 1 from public.commercial_team_members m
      where m.team_id = v_unit.source_commercial_team_id and m.seller_user_id = v_user and m.active) then
    return jsonb_build_object('acao', 'ja_na_equipe', 'externalEffects', false) || v_now;
  end if;
  if v_user in (v_actor, v_unit.franchise_owner_user_id, v_unit.supervisor_user_id)
    or not exists (select 1 from auth.users u where u.id = v_user and u.email_confirmed_at is not null)
    or not private.eva_franquia_alvo_so_vendedor(p_empresa_id, v_user)
    or not private.eva_revenda_seller_eligible(p_empresa_id, v_unit, v_user) then
    return jsonb_build_object('acao', 'indisponivel', 'externalEffects', false) || v_now;
  end if;
  return jsonb_build_object('acao', 'vincular', 'userId', v_user, 'externalEffects', false) || v_now;
end; $$;
revoke all on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text, uuid) from public, anon, authenticated;
grant execute on function public.eva_franquia_supervisor_convite_preparar(uuid, uuid, text, uuid) to service_role;

notify pgrst, 'reload schema';
commit;
