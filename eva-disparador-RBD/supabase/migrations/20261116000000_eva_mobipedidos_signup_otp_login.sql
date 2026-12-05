-- MobiPedidos, autocadastro (3ª leva): o OTP do WhatsApp da EVA é a prova e o login é o telefone.
--
-- Pedido do dono: "vamos usar a confirmacao via otp da eva, vamos separa um chip depois so pra
-- mobimedical". Sai o CAPTCHA obrigatório, sai o SMTP e sai o e-mail como prova.
--
-- * Identidade (site): a conta nasce com um e-mail SINTÉTICO derivado do número validado
--   (wa<numero>@login.pedidos.yattatecnologia.com, private.eva_mobipedidos_signup_login_email),
--   já confirmado, porque o número foi provado pelo código. O login é "WhatsApp + senha": o site
--   converte o número nesse e-mail. Não é preciso ligar o provedor de telefone do Supabase Auth.
-- * O e-mail que a pessoa digita fica só no cadastro, como contato NÃO confirmado: não vai para
--   auth.users nem para profiles, então não serve de login, não acha conta no convite da franquia e
--   nunca colide com conta de outra pessoa. Por isso a reserva NÃO olha se o e-mail tem conta: a
--   resposta não revela quem tem conta (revisão de segurança, 09/11).
-- * O domínio do login (login.pedidos.yattatecnologia.com) não existe no DNS (NXDOMAIN, sem MX):
--   o reset de senha por e-mail para ele não entrega nada. O site recusa esse reset e manda para a
--   recuperação pelo WhatsApp. Publicar um null MX ("MX 0 .") é tarefa de DNS do dono.
-- * Senha: criada no próprio fluxo, depois do código certo. O código certo devolve um token de uso
--   único (só o hash fica aqui, 15 minutos); a Edge troca o token pela conta (_password_claim), cria
--   o usuário com a senha e a loja nasce na hora (_provision_phone). A senha nunca passa pelo banco.
-- * Chip do código: MOBIPEDIDOS_SIGNUP_OTP_DEVICE na Edge (p_device_id). Sem ele, a rota de OTP da
--   EVA (private.eva_patient_self_registration_active_route). Chip informado e desconectado:
--   NO_ROUTE (não cai na rota padrão).
-- * Cadastro do site sem conta criada em 60 minutos expira e libera o CNPJ (antes: 48 h).
-- * Sem CAPTCHA, o chip é protegido por um teto global de ENVIOS de código por hora (cadastro e
--   recuperação, qualquer status, inclusive LOCKED e FAILED), p_hourly_limit vindo da Edge
--   (MOBIPEDIDOS_SIGNUP_CODES_HOURLY_LIMIT, padrão 60), além dos 6 por número em 24 h.
-- * Esqueci a senha (conta do número): código pelo WhatsApp para o número da conta, token de uso
--   único e senha nova (private.eva_mobipedidos_login_recoveries e _recovery_*). Número sem conta
--   recebe a mesma resposta e nenhuma mensagem.
-- * O caminho antigo do código (_phone_code_issue e _phone_code_verify, 20261115100000) perde o
--   GRANT: só o novo emite e confere código.
-- * Convite de supervisor (franquia): vincular agora exige que o e-mail da conta em auth.users seja
--   o próprio e-mail convidado. Antes, um profiles.email trocado apontava para a conta de outro.
--
-- O canal WhatsApp e o complete seguem nas funções da 2ª leva (_reserve, _provision, _fail,
-- _stale_user); o site passa a usar _otp_issue, _otp_verify, _password_claim, _provision_phone,
-- _stale_login e _recovery_*.
-- Flags: as mesmas, todas DESLIGADAS (eva.mobipedidos_self_signup e _phone_code abrem o site).
-- dono: Diretoria (Ederson) liga as flags com a coordenação, depois da revisão de segurança.
-- SECURITY DEFINER (justificativa): as tabelas são privadas, sem GRANT para papel de API; as funções
-- checam auth.role() = service_role, leem auth.users, profiles, devices e a rota de chip privada e
-- chamam pedidos.mobipedidos_apply_eva_provision. search_path vazio.
-- Rollback: forward-fix (flag desligada fecha o site; as colunas novas ficam vazias).
begin;

alter table private.eva_mobipedidos_signups
  add column password_setup_hash text
    check (password_setup_hash is null or password_setup_hash ~ '^[0-9a-f]{64}$'),
  add column password_setup_expires_at timestamptz,
  add column password_set_at timestamptz;

-- O login de quem se cadastrou pelo site: o número validado vira um e-mail que ninguém recebe.
create function private.eva_mobipedidos_signup_login_email(p_phone text)
returns text language sql immutable set search_path = '' as $$
  select case when p_phone ~ '^[0-9]{10,13}$'
    then 'wa' || p_phone || '@login.pedidos.yattatecnologia.com' end;
$$;
revoke all on function private.eva_mobipedidos_signup_login_email(text) from public, anon, authenticated, service_role;

-- Reserva (versão da 2ª leva com uma mudança): o cadastro do site sem conta criada em 60 minutos
-- expira. O e-mail é só contato: a reserva não consulta contas por ele (não revela quem tem conta).
-- SECURITY DEFINER (justificativa): grava tabela privada e lê pedidos.eva_installations,
-- pedidos.store_settings e as assinaturas privadas; EXECUTE só service_role e checa auth.role().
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
  -- Expiram e liberam o CNPJ: número não validado em 30 minutos, cadastro do site sem conta em
  -- 60 minutos e qualquer cadastro sem loja em 48 h.
  update private.eva_mobipedidos_signups
  set status = 'FAILED', error_code = 'expired', updated_at = now()
  where status = 'RESERVED'
    and (created_at < now() - interval '48 hours'
      or (phone_verified_at is null and created_at < now() - interval '30 minutes')
      or (channel = 'SITE' and password_set_at is null and created_at < now() - interval '60 minutes'));

  select * into v_live from private.eva_mobipedidos_signups s
  where s.cnpj = v_cnpj and s.status <> 'FAILED';
  if v_live.id is not null then
    -- A mesma pessoa pedindo de novo antes de terminar: outro código (site) ou o e-mail (chat).
    if v_live.status = 'RESERVED' and v_live.email = v_email and v_live.channel = v_channel
      and v_live.phone is not distinct from v_phone and v_live.password_set_at is null then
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

-- Recuperação de senha da conta do número (site). Um pedido por linha; o id vem da Edge (o HMAC
-- do código é amarrado a ele). user_id nulo: número sem conta, nenhuma mensagem sai.
create table private.eva_mobipedidos_login_recoveries (
  id uuid primary key,
  phone text not null check (phone ~ '^[0-9]{10,13}$'),
  user_id uuid references auth.users(id) on delete cascade,
  status text not null default 'OPEN' check (status in ('OPEN', 'DONE', 'FAILED')),
  code_hash text check (code_hash is null or code_hash ~ '^[0-9a-f]{64}$'),
  code_expires_at timestamptz,
  attempts integer not null default 0 check (attempts between 0 and 5),
  sends integer not null default 0 check (sends between 0 and 3),
  sent_at timestamptz,
  setup_hash text check (setup_hash is null or setup_hash ~ '^[0-9a-f]{64}$'),
  setup_expires_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index eva_mobipedidos_login_recoveries_phone_idx on private.eva_mobipedidos_login_recoveries (phone, sent_at desc);
create index eva_mobipedidos_login_recoveries_sent_idx on private.eva_mobipedidos_login_recoveries (sent_at desc);
create index eva_mobipedidos_login_recoveries_user_idx
  on private.eva_mobipedidos_login_recoveries (user_id) where user_id is not null;
alter table private.eva_mobipedidos_login_recoveries enable row level security;
revoke all on private.eva_mobipedidos_login_recoveries from public, anon, authenticated, service_role;
create policy eva_mobipedidos_login_recoveries_service_only on private.eva_mobipedidos_login_recoveries
  for all to service_role using (true) with check (true);

create index eva_mobipedidos_signups_code_sent_idx
  on private.eva_mobipedidos_signups (phone_code_sent_at desc) where phone_code_sent_at is not null;

-- Códigos que saíram do chip na última hora (cadastro e recuperação de conta real), em qualquer
-- status: cadastro LOCKED ou FAILED também conta. Conta por cadastro tocado na hora, para cima.
-- SECURITY DEFINER (justificativa): lê as tabelas privadas; sem GRANT.
create function private.eva_mobipedidos_signup_codes_last_hour()
returns integer language sql stable security definer set search_path = '' as $$
  select (coalesce((select sum(s.phone_code_sends) from private.eva_mobipedidos_signups s
                    where s.phone_code_sent_at > now() - interval '1 hour'), 0)
        + coalesce((select sum(r.sends) from private.eva_mobipedidos_login_recoveries r
                    where r.sent_at > now() - interval '1 hour' and r.user_id is not null), 0))::integer;
$$;
revoke all on function private.eva_mobipedidos_signup_codes_last_hour() from public, anon, authenticated, service_role;

-- Códigos pedidos para um número em 24 h (cadastro e recuperação, com ou sem conta).
-- SECURITY DEFINER (justificativa): lê as tabelas privadas; sem GRANT.
create function private.eva_mobipedidos_signup_codes_phone_day(p_phone text)
returns integer language sql stable security definer set search_path = '' as $$
  select (coalesce((select sum(s.phone_code_sends) from private.eva_mobipedidos_signups s
                    where s.phone = p_phone and s.phone_code_sent_at > now() - interval '24 hours'), 0)
        + coalesce((select sum(r.sends) from private.eva_mobipedidos_login_recoveries r
                    where r.phone = p_phone and r.sent_at > now() - interval '24 hours'), 0))::integer;
$$;
revoke all on function private.eva_mobipedidos_signup_codes_phone_day(text) from public, anon, authenticated, service_role;

-- O chip do código: o informado (uazapi conectado) ou, sem ele, a rota de OTP da EVA.
-- SECURITY DEFINER (justificativa): lê devices e a rota de chip privada; sem GRANT.
create function private.eva_mobipedidos_signup_otp_route(p_device_id uuid)
returns table(device_id uuid, instance_name text, api_url text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if p_device_id is not null then
    return query select d.id, d.instance_name::text, d.api_url::text from public.devices d
      where d.id = p_device_id and d.status::text = 'connected' and d.provider::text = 'uazapi';
  else
    return query select r.device_id, r.instance_name, r.api_url
      from private.eva_patient_self_registration_active_route() r limit 1;
  end if;
end; $$;
revoke all on function private.eva_mobipedidos_signup_otp_route(uuid) from public, anon, authenticated, service_role;

-- Prepara o envio do código (site): grava o HMAC e devolve o chip. Status: READY, RATE_LIMITED
-- (3 envios por cadastro, 60 s entre eles, 6 por número em 24 h, teto global por hora),
-- NO_ROUTE, DISABLED ou INVALID.
-- Número já validado mas conta ainda não criada (a pessoa voltou): o código novo zera a validação
-- e o token da senha; as tentativas erradas não zeram.
-- p_device_id: o chip separado para o cadastro (MOBIPEDIDOS_SIGNUP_OTP_DEVICE); só chip uazapi
-- conectado. Sem ele, a rota de OTP da EVA.
-- SECURITY DEFINER (justificativa): grava tabela privada e lê devices e a rota de chip privada;
-- EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_otp_issue(p_signup_id uuid, p_code_hash text,
  p_device_id uuid default null, p_hourly_limit integer default 60)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups; v_device uuid; v_instance text; v_api text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_code_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  if not private.eva_mobipedidos_signup_open('SITE', null) then
    return jsonb_build_object('status', 'DISABLED'); end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status <> 'RESERVED' or v.channel <> 'SITE' or v.password_set_at is not null
    or v.created_at < now() - interval '30 minutes' then
    return jsonb_build_object('status', 'INVALID'); end if;
  if v.phone_code_sends >= 3 or v.phone_code_sent_at > now() - interval '60 seconds' then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;
  -- Teto diário por número (cadastro e recuperação): ninguém usa o chip para inundar um número.
  if private.eva_mobipedidos_signup_codes_phone_day(v.phone) >= 6 then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;
  -- Teto global por hora: protege o chip (banimento) quando não há CAPTCHA.
  if private.eva_mobipedidos_signup_codes_last_hour() >= greatest(1, least(coalesce(p_hourly_limit, 60), 1000)) then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;
  select r.device_id, r.instance_name, r.api_url into v_device, v_instance, v_api
  from private.eva_mobipedidos_signup_otp_route(p_device_id) r limit 1;
  if v_device is null then return jsonb_build_object('status', 'NO_ROUTE'); end if;
  update private.eva_mobipedidos_signups
  set phone_code_hash = p_code_hash, phone_code_expires_at = now() + interval '10 minutes',
      phone_code_sends = phone_code_sends + 1, phone_code_sent_at = now(),
      phone_verified_at = null, password_setup_hash = null, password_setup_expires_at = null,
      updated_at = now()
  where id = v.id;
  return jsonb_build_object('status', 'READY', 'deviceId', v_device, 'instanceName', v_instance,
    'apiUrl', v_api, 'phone', v.phone, 'generation', v.phone_code_sends + 1);
end; $$;
revoke all on function public.eva_mobipedidos_signup_otp_issue(uuid, text, uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_otp_issue(uuid, text, uuid, integer) to service_role;

-- O caminho antigo do código (2ª leva) sai de uso: sem GRANT, só o novo emite e confere.
revoke all on function public.eva_mobipedidos_signup_phone_code_issue(uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.eva_mobipedidos_signup_phone_code_verify(uuid, text) from public, anon, authenticated, service_role;

-- Confere o código (site). Código certo: o número fica validado e o hash do token da senha (gerado
-- na Edge) vale 15 minutos. Status: VERIFIED, INVALID (com as tentativas que restam), EXPIRED ou
-- LOCKED (5ª falha: o cadastro cai e o CNPJ fica livre). No máximo 5 palpites por cadastro.
-- SECURITY DEFINER (justificativa): grava tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_otp_verify(p_signup_id uuid, p_code_hash text, p_setup_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_code_hash, '') !~ '^[0-9a-f]{64}$' or coalesce(p_setup_hash, '') !~ '^[0-9a-f]{64}$'
    or p_code_hash = p_setup_hash then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status <> 'RESERVED' or v.channel <> 'SITE' or v.phone_code_hash is null
    or v.password_set_at is not null then
    return jsonb_build_object('status', 'INVALID', 'remaining', 0); end if;
  if v.phone_code_expires_at <= now() then
    update private.eva_mobipedidos_signups set phone_code_hash = null, updated_at = now() where id = v.id;
    return jsonb_build_object('status', 'EXPIRED'); end if;
  if v.phone_code_hash = p_code_hash then
    update private.eva_mobipedidos_signups
    set phone_verified_at = now(), phone_code_hash = null, phone_code_expires_at = null,
        password_setup_hash = p_setup_hash, password_setup_expires_at = now() + interval '15 minutes',
        updated_at = now()
    where id = v.id;
    return jsonb_build_object('status', 'VERIFIED');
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
revoke all on function public.eva_mobipedidos_signup_otp_verify(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_otp_verify(uuid, text, text) to service_role;

-- Troca o token da senha pela criação da conta, uma vez só: quem chama primeiro leva; o token sai.
-- Status: READY (com o e-mail de login sintético e o nome) ou INVALID (token errado, vencido, já
-- usado ou cadastro fora do site). O token tem 256 bits: não há contador de tentativas.
-- SECURITY DEFINER (justificativa): grava tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_password_claim(p_signup_id uuid, p_setup_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_setup_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status <> 'RESERVED' or v.channel <> 'SITE' or v.phone_verified_at is null
    or v.password_set_at is not null or v.password_setup_hash is distinct from p_setup_hash
    or v.password_setup_expires_at <= now() or v.created_at < now() - interval '60 minutes' then
    return jsonb_build_object('status', 'INVALID'); end if;
  update private.eva_mobipedidos_signups
  set password_set_at = now(), password_setup_hash = null, password_setup_expires_at = null, updated_at = now()
  where id = v.id;
  return jsonb_build_object('status', 'READY',
    'loginEmail', private.eva_mobipedidos_signup_login_email(v.phone),
    'name', coalesce(v.owner_name, v.store_name));
end; $$;
revoke all on function public.eva_mobipedidos_signup_password_claim(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_password_claim(uuid, text) to service_role;

-- A loja do site nasce aqui, para o usuário que ESTE cadastro criou: e-mail de login sintético do
-- número validado, marca do cadastro em app_metadata e a senha já criada no fluxo. O e-mail de
-- contato não vai para profiles nem para a loja. O request_id torna a repetição segura.
-- SECURITY DEFINER (justificativa): lê auth.users, grava profiles e tabela privada e chama
-- pedidos.mobipedidos_apply_eva_provision; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_provision_phone(p_signup_id uuid, p_user_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_signups; v_user uuid; v_login text; v_receipt jsonb; v_restaurant uuid; v_name text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  select * into v from private.eva_mobipedidos_signups where id = p_signup_id for update;
  if v.id is null or v.status = 'FAILED' or v.channel <> 'SITE' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  if v.status = 'PROVISIONED' then
    if v.admin_user_id is distinct from p_user_id then
      raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
    return jsonb_build_object('status', 'PROVISIONED', 'restaurantId', v.restaurant_id,
      'storeSlug', (select r.slug from pedidos.restaurants r where r.id = v.restaurant_id));
  end if;
  if v.phone_verified_at is null or v.password_set_at is null then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  v_login := private.eva_mobipedidos_signup_login_email(v.phone);
  select u.id into v_user from auth.users u
  where u.id = p_user_id and lower(u.email) = v_login and u.email_confirmed_at is not null
    and u.raw_app_meta_data ->> 'eva_mobipedidos_signup' = v.id::text;
  if v_user is null then raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  v_name := coalesce(v.owner_name, v.store_name);
  -- O provisionamento exige perfil ativo. Perfil não dá papel nenhum na EVA: só a loja.
  insert into public.profiles (id, name, email, active)
  values (v_user, left(v_name, 120), v_login, true)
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
    'cnpj', case when v.cnpj ~ '^[0-9]{14}$' then v.cnpj end,
    'admin', jsonb_build_object('eva_user_id', v_user, 'name', left(v_name, 120), 'email', v_login))));
  v_restaurant := (v_receipt ->> 'restaurant_id')::uuid;
  update private.eva_mobipedidos_signups
  set status = 'PROVISIONED', admin_user_id = v_user, restaurant_id = v_restaurant, error_code = null,
      updated_at = now()
  where id = v.id;
  return jsonb_build_object('status', 'PROVISIONED', 'restaurantId', v_restaurant,
    'storeSlug', v_receipt ->> 'store_slug');
end; $$;
revoke all on function public.eva_mobipedidos_signup_provision_phone(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_provision_phone(uuid, uuid) to service_role;

-- Conta de login que um cadastro do site morto deixou (a loja não nasceu): só e-mail sintético, só a
-- marca de um cadastro FAILED, nunca entrou e sem perfil. A Edge pode apagá-la para o número
-- tentar de novo. Conta com loja, usada ou sem a marca nunca sai daqui.
-- SECURITY DEFINER (justificativa): lê auth.users e a tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_stale_login(p_login_email text)
returns uuid language plpgsql stable security definer set search_path = '' as $$
declare v_user uuid; v_email text := lower(btrim(coalesce(p_login_email, '')));
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  select u.id into v_user from auth.users u
  join private.eva_mobipedidos_signups s on s.id::text = u.raw_app_meta_data ->> 'eva_mobipedidos_signup'
  where lower(u.email) = v_email and s.channel = 'SITE' and s.status = 'FAILED'
    and private.eva_mobipedidos_signup_login_email(s.phone) = v_email
    and u.last_sign_in_at is null
    and not exists (select 1 from public.profiles p where p.id = u.id)
  limit 1;
  return v_user;
end; $$;
revoke all on function public.eva_mobipedidos_signup_stale_login(text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_stale_login(text) to service_role;

-- A conta de login do número (site) com loja: marca de um cadastro PROVISIONED do site e o e-mail de
-- login daquele número. Qualquer outra conta nunca entra na recuperação.
-- SECURITY DEFINER (justificativa): lê auth.users e a tabela privada; sem GRANT.
create function private.eva_mobipedidos_signup_login_user(p_phone text)
returns uuid language sql stable security definer set search_path = '' as $$
  select u.id from auth.users u
  join private.eva_mobipedidos_signups s on s.id::text = u.raw_app_meta_data ->> 'eva_mobipedidos_signup'
  where lower(u.email) = private.eva_mobipedidos_signup_login_email(p_phone)
    and s.channel = 'SITE' and s.status = 'PROVISIONED' and s.admin_user_id = u.id and s.phone = p_phone
  limit 1;
$$;
revoke all on function private.eva_mobipedidos_signup_login_user(text) from public, anon, authenticated, service_role;

-- Esqueci a senha: pede (ou repede, mesmo id) o código para o número. Status: READY (com o chip;
-- só para número com conta), SILENT (número sem conta: a Edge responde igual e nada sai),
-- RATE_LIMITED (3 envios por pedido, 60 s, 6 por número em 24 h, teto global), NO_ROUTE,
-- DISABLED ou INVALID (pedido vencido, fechado ou de outro número). Pedido vale 30 minutos.
-- SECURITY DEFINER (justificativa): grava tabela privada, lê auth.users e a rota de chip;
-- EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_recovery_issue(p_recovery_id uuid, p_phone text, p_code_hash text,
  p_device_id uuid default null, p_hourly_limit integer default 60)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_login_recoveries; v_device uuid; v_instance text; v_api text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if p_recovery_id is null or coalesce(p_code_hash, '') !~ '^[0-9a-f]{64}$'
    or coalesce(p_phone, '') !~ '^[0-9]{10,13}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  if not private.eva_mobipedidos_signup_open('SITE', null) then
    return jsonb_build_object('status', 'DISABLED'); end if;
  insert into private.eva_mobipedidos_login_recoveries (id, phone, user_id)
  values (p_recovery_id, p_phone, private.eva_mobipedidos_signup_login_user(p_phone))
  on conflict (id) do nothing;
  select * into v from private.eva_mobipedidos_login_recoveries where id = p_recovery_id for update;
  if v.phone <> p_phone or v.status <> 'OPEN' or v.created_at < now() - interval '30 minutes' then
    return jsonb_build_object('status', 'INVALID'); end if;
  if v.sends >= 3 or v.sent_at > now() - interval '60 seconds'
    or private.eva_mobipedidos_signup_codes_phone_day(v.phone) >= 6
    -- O teto global vale igual para número com e sem conta (a resposta não revela quem tem conta);
    -- só envio de verdade conta nele.
    or private.eva_mobipedidos_signup_codes_last_hour() >= greatest(1, least(coalesce(p_hourly_limit, 60), 1000)) then
    return jsonb_build_object('status', 'RATE_LIMITED'); end if;
  select r.device_id, r.instance_name, r.api_url into v_device, v_instance, v_api
  from private.eva_mobipedidos_signup_otp_route(p_device_id) r limit 1;
  if v_device is null then return jsonb_build_object('status', 'NO_ROUTE'); end if;
  update private.eva_mobipedidos_login_recoveries
  set code_hash = p_code_hash, code_expires_at = now() + interval '10 minutes', sends = sends + 1,
      sent_at = now(), setup_hash = null, setup_expires_at = null, updated_at = now()
  where id = v.id;
  if v.user_id is null then return jsonb_build_object('status', 'SILENT'); end if;
  return jsonb_build_object('status', 'READY', 'deviceId', v_device, 'instanceName', v_instance,
    'apiUrl', v_api, 'phone', v.phone, 'generation', v.sends + 1);
end; $$;
revoke all on function public.eva_mobipedidos_signup_recovery_issue(uuid, text, text, uuid, integer) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_recovery_issue(uuid, text, text, uuid, integer) to service_role;

-- Confere o código da recuperação. Certo (e só para número com conta): VERIFIED e o hash do token
-- da senha nova por 15 minutos. INVALID (com as tentativas que restam), EXPIRED ou LOCKED (5ª falha).
-- SECURITY DEFINER (justificativa): grava tabela privada; EXECUTE só service_role e checa auth.role().
create function public.eva_mobipedidos_signup_recovery_verify(p_recovery_id uuid, p_code_hash text, p_setup_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_login_recoveries;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_code_hash, '') !~ '^[0-9a-f]{64}$' or coalesce(p_setup_hash, '') !~ '^[0-9a-f]{64}$'
    or p_code_hash = p_setup_hash then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  select * into v from private.eva_mobipedidos_login_recoveries where id = p_recovery_id for update;
  if v.id is null or v.status <> 'OPEN' or v.code_hash is null then
    return jsonb_build_object('status', 'INVALID', 'remaining', 0); end if;
  if v.code_expires_at <= now() then
    update private.eva_mobipedidos_login_recoveries set code_hash = null, updated_at = now() where id = v.id;
    return jsonb_build_object('status', 'EXPIRED'); end if;
  if v.user_id is not null and v.code_hash = p_code_hash then
    update private.eva_mobipedidos_login_recoveries
    set code_hash = null, code_expires_at = null, setup_hash = p_setup_hash,
        setup_expires_at = now() + interval '15 minutes', updated_at = now()
    where id = v.id;
    return jsonb_build_object('status', 'VERIFIED');
  end if;
  if v.attempts + 1 >= 5 then
    update private.eva_mobipedidos_login_recoveries
    set attempts = 5, code_hash = null, status = 'FAILED', updated_at = now() where id = v.id;
    return jsonb_build_object('status', 'LOCKED');
  end if;
  update private.eva_mobipedidos_login_recoveries set attempts = attempts + 1, updated_at = now() where id = v.id;
  return jsonb_build_object('status', 'INVALID', 'remaining', 4 - v.attempts);
end; $$;
revoke all on function public.eva_mobipedidos_signup_recovery_verify(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_recovery_verify(uuid, text, text) to service_role;

-- Troca o token pela senha nova, uma vez só. READY devolve a conta (conferida de novo: ainda a
-- conta de login do número, com loja) e o e-mail de login; INVALID em qualquer outro caso.
-- SECURITY DEFINER (justificativa): grava tabela privada e lê auth.users; EXECUTE só service_role
-- e checa auth.role().
create function public.eva_mobipedidos_signup_recovery_claim(p_recovery_id uuid, p_setup_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_mobipedidos_login_recoveries;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'mobipedidos_signup_access_denied' using errcode = '42501'; end if;
  if coalesce(p_setup_hash, '') !~ '^[0-9a-f]{64}$' then
    raise exception 'mobipedidos_signup_invalid_input' using errcode = '22023'; end if;
  select * into v from private.eva_mobipedidos_login_recoveries where id = p_recovery_id for update;
  if v.id is null or v.status <> 'OPEN' or v.user_id is null or v.setup_hash is distinct from p_setup_hash
    or v.setup_expires_at <= now() or v.created_at < now() - interval '30 minutes'
    or private.eva_mobipedidos_signup_login_user(v.phone) is distinct from v.user_id then
    return jsonb_build_object('status', 'INVALID'); end if;
  update private.eva_mobipedidos_login_recoveries
  set status = 'DONE', setup_hash = null, setup_expires_at = null, updated_at = now() where id = v.id;
  return jsonb_build_object('status', 'READY', 'userId', v.user_id,
    'loginEmail', private.eva_mobipedidos_signup_login_email(v.phone));
end; $$;
revoke all on function public.eva_mobipedidos_signup_recovery_claim(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_mobipedidos_signup_recovery_claim(uuid, text) to service_role;

-- Convite de supervisor (versão da 20261115100000): vincular agora exige que a conta encontrada
-- tenha em auth.users o MESMO e-mail convidado, já confirmado. Um profiles.email trocado (ou o
-- contato de um cadastro) nunca aponta para a conta de outra pessoa.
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
    or not exists (select 1 from auth.users u where u.id = v_user and u.email_confirmed_at is not null
                   and lower(u.email) = v_email)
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
