-- MobiMedical pelo WhatsApp (frente C1, 26/10): cadastro, consentimento, PIN e
-- pagamento 100% pelo chat, no mesmo fluxo do portal.
--
-- Decisão do dono: o cliente pode comprar, se cadastrar (com o PIN) e pagar pelo
-- WhatsApp, com resultado idêntico ao do portal. Por isso esta migration NÃO cria
-- outro jeito de nascer paciente: o chat usa as MESMAS peças do portal.
--   * Paciente: o mesmo desafio verificado do autocadastro
--     (private.eva_patient_self_registration_challenges, status VERIFIED) e a mesma
--     função que cria perfil, papel e identidade (public.eva_patient_self_registration_bind_account).
--     O celular é provado pela própria conversa do WhatsApp (o código do portal também
--     chega pelo WhatsApp). O hook de Auth (eva_patient_auth_before_user_created) já
--     aceita criar o usuário de um desafio VERIFIED com o mesmo celular.
--   * Consentimento: mesma tabela do portal, versão portal-patient-registration-v2,
--     canal novo WHATSAPP_CHAT; aceite da Política e dos Termos VIGENTES (versão e
--     SHA-256 do registro, como no portal); o SHA-256 do texto curto mostrado no chat
--     fica na sessão e no ledger.
--   * PIN: mesmo hash do portal (bcrypt custo 10 de HMAC(pepper, "account-pin", pin));
--     o HMAC é feito na Edge com o mesmo pepper do BFF; aqui só chega o HMAC.
--   * Pagamento: a Edge abre um "dispositivo" de 10 minutos para a sessão nativa do
--     titular (mesma tabela private.eva_patient_auth_devices e mesma prova
--     x-eva-patient-proof) e chama a MESMA Edge do portal (eva-patient-plan-checkout).
--
-- Segurança e LGPD:
--   * CPF, PIN e data de nascimento digitados no chat são tirados da mensagem pela
--     Edge ANTES de gravar e antes de qualquer IA. A mensagem fica como "[CPF recebido]".
--     O valor vai para private.eva_whatsapp_chat_sealed_inputs (15 minutos, lido uma vez
--     e apagado) e daí para o rascunho da sessão.
--   * O rascunho (nome, nascimento, CPF, dependentes) vive em tabela private, sem GRANT,
--     e é apagado ao concluir, cancelar ou expirar (7 dias). O CPF definitivo fica só em
--     eva_identity_profiles, como no portal. O nascimento só serve para conferir a
--     maioridade do titular: a EVA não tem campo de nascimento e nada é guardado.
--   * Nenhum CPF, PIN, código ou nascimento vai para o ledger, para log ou para a IA.
--   * Número seguro (dono): conversando pelo WhatsApp do cadastro, nada pede PIN nem código
--     (cadastro, pagamento, consulta, ver dados, novo PIN). De OUTRO número, as ações sensíveis
--     pedem o PIN ou um código enviado ao WhatsApp cadastrado (vale 15 min). 5 PINs errados
--     travam a conta até um PIN novo.
--   * Dependente: CPF válido e celular sempre (o do titular serve para menor sem celular),
--     mesma validação das RPCs de dependente do portal (20261028520000) quando publicada.
--
-- Tudo DESLIGADO: flag eva.whatsapp_cadastro_chat nasce OFF. Com a flag OFF as RPCs
-- respondem enabled=false e não escrevem nada; a Edge não muda nenhuma mensagem.
-- dono: Ederson (Diretoria) liga com o coordenador depois da homologação e da revisão humana.
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas do schema private
-- (sessão do chat, desafio e consentimento do autocadastro, contas e dispositivos do
-- paciente) e auth.users/auth.sessions, sem GRANT para ninguém, como o comando de acesso
-- do paciente (eva_patient_auth_command). Execução só para service_role (Edges
-- process-message, uazapi/evolution/whatsapp-cloud webhooks e followup-engine); os
-- auxiliares e o gatilho não têm GRANT algum.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.whatsapp_cadastro_chat',false)
on conflict(flag_key) do nothing;

-- 1. Canal WHATSAPP_CHAT e consentimento v2 nas tabelas do portal (só relaxa checks).
-- Compatível com 20261028340000 (#931): se a v2 já estiver liberada, nada muda aqui.
do $$
declare
  c record;
  v_def text;
begin
  for c in
    select con.conrelid::regclass as rel, con.conname, pg_catalog.pg_get_constraintdef(con.oid) as def
      from pg_catalog.pg_constraint con
     where con.conrelid in (
             'private.eva_patient_self_registration_challenges'::regclass,
             'private.eva_patient_self_registration_consents'::regclass)
       and con.contype = 'c'
       and pg_catalog.pg_get_constraintdef(con.oid) like '%consent_version%portal-patient-registration-v1%'
  loop
    if c.def not like '%portal-patient-registration-v2%' then
      execute format('alter table %s drop constraint %I', c.rel, c.conname);
      execute format('alter table %s add constraint %I check (consent_version in (%L, %L))',
        c.rel, c.conname, 'portal-patient-registration-v1', 'portal-patient-registration-v2');
    end if;
  end loop;

  for c in
    select con.conrelid::regclass as rel, con.conname, pg_catalog.pg_get_constraintdef(con.oid) as def
      from pg_catalog.pg_constraint con
     where con.conrelid in (
             'private.eva_patient_self_registration_consents'::regclass,
             'private.eva_patient_privacy_acceptances'::regclass,
             'private.eva_patient_terms_acceptances'::regclass)
       and con.contype = 'c'
       and pg_catalog.pg_get_constraintdef(con.oid) like '%channel%PATIENT_PORTAL%'
  loop
    v_def := c.def;
    if v_def not like '%WHATSAPP_CHAT%' then
      execute format('alter table %s drop constraint %I', c.rel, c.conname);
      execute format('alter table %s add constraint %I check (channel in (%L, %L))',
        c.rel, c.conname, 'PATIENT_PORTAL', 'WHATSAPP_CHAT');
    end if;
  end loop;
end
$$;

-- 2. Sessão do chat (máquina de estados por conversa) e entradas lacradas.
create table private.eva_whatsapp_chat_sessions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  conversation_id uuid not null unique references public.conversations(id) on delete cascade,
  contact_phone text not null check (contact_phone ~ '^[0-9]{10,15}$'),
  flow text not null default 'REGISTRATION'
    check (flow in ('REGISTRATION','CHECKOUT','PIN_VERIFY','PIN_RESET','MENU')),
  step text not null check (step ~ '^[A-Z_]{2,40}$'),
  return_step text check (return_step is null or return_step ~ '^[A-Z_]{2,40}$'),
  status text not null default 'ACTIVE' check (status in ('ACTIVE','COMPLETED','CANCELLED','EXPIRED','HUMAN')),
  invalid_count integer not null default 0 check (invalid_count between 0 and 20),
  -- Rascunho do cadastro: apagado ao concluir, cancelar ou expirar.
  full_name text check (full_name is null or char_length(full_name) between 3 and 120),
  birth_date date,
  cpf_digits text check (cpf_digits is null or cpf_digits ~ '^[0-9]{11}$'),
  dependents jsonb not null default '[]'::jsonb
    check (jsonb_typeof(dependents) = 'array' and jsonb_array_length(dependents) <= 4),
  draft_dependent jsonb check (draft_dependent is null or jsonb_typeof(draft_dependent) = 'object'),
  consent_at timestamptz,
  consent_text_sha256 text check (consent_text_sha256 is null or consent_text_sha256 ~ '^[0-9a-f]{64}$'),
  pin_pending_hash text check (pin_pending_hash is null or pin_pending_hash ~ '^[$]2[abxy][$][0-9]{2}[$][./A-Za-z0-9]{53}$'),
  challenge_id uuid,
  -- Conta (depois do cadastro ou quando o CPF/celular já tinha conta).
  user_id uuid references auth.users(id) on delete set null,
  pin_verified_until timestamptz,
  pin_failures integer not null default 0 check (pin_failures between 0 and 5),
  otp_sha256 text check (otp_sha256 is null or otp_sha256 ~ '^[0-9a-f]{64}$'),
  otp_expires_at timestamptz,
  otp_attempts integer not null default 0 check (otp_attempts between 0 and 5),
  otp_window_started_at timestamptz,
  otp_issued_count integer not null default 0 check (otp_issued_count between 0 and 3),
  otp_verified_at timestamptz,
  -- Plano e pagamento.
  plan_code text check (plan_code is null or plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')),
  checkout_status text check (checkout_status is null or checkout_status ~ '^[A-Z_]{2,30}$'),
  checkout_requested_at timestamptz,
  paid_at timestamptz,
  welcome_sent_at timestamptz,
  -- Retomada pelo follow-up.
  last_inbound_at timestamptz not null default now(),
  resume_count integer not null default 0 check (resume_count between 0 and 2),
  last_resume_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '7 days'
);
create index eva_whatsapp_chat_sessions_phone_idx
  on private.eva_whatsapp_chat_sessions(empresa_id, contact_phone) where status = 'ACTIVE';
create index eva_whatsapp_chat_sessions_user_idx
  on private.eva_whatsapp_chat_sessions(user_id) where user_id is not null;
create index eva_whatsapp_chat_sessions_expiry_idx
  on private.eva_whatsapp_chat_sessions(expires_at) where status = 'ACTIVE';
alter table private.eva_whatsapp_chat_sessions enable row level security;
create policy eva_whatsapp_chat_sessions_no_api on private.eva_whatsapp_chat_sessions
  for all to public using (false) with check (false);
revoke all on private.eva_whatsapp_chat_sessions from public, anon, authenticated, service_role;

-- O valor sensível tirado de uma mensagem antes de gravá-la: lido uma vez e apagado.
create table private.eva_whatsapp_chat_sealed_inputs (
  message_id uuid primary key references public.messages(id) on delete cascade,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  kind text not null check (kind in ('CPF','PIN','BIRTH_DATE','OTP')),
  value text not null check (char_length(value) between 4 and 20),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '15 minutes'
);
create index eva_whatsapp_chat_sealed_inputs_expiry_idx on private.eva_whatsapp_chat_sealed_inputs(expires_at);
alter table private.eva_whatsapp_chat_sealed_inputs enable row level security;
create policy eva_whatsapp_chat_sealed_inputs_no_api on private.eva_whatsapp_chat_sealed_inputs
  for all to public using (false) with check (false);
revoke all on private.eva_whatsapp_chat_sealed_inputs from public, anon, authenticated, service_role;

-- 3. Auxiliares (sem GRANT).
create function private.eva_whatsapp_chat_phone(p_raw text)
returns text language plpgsql immutable set search_path = '' as $$
declare d text := regexp_replace(regexp_replace(coalesce(p_raw, ''), '@.*$', ''), '[^0-9]', '', 'g');
begin
  -- Mesmo critério de canonicalBrazilianWhatsAppPhone (_shared/phone.ts).
  d := private.eva_br_mobile_ninth_digit(d);
  if length(d) in (10, 11) then d := '55' || d; end if;
  return d;
end $$;
revoke all on function private.eva_whatsapp_chat_phone(text) from public, anon, authenticated, service_role;

create function private.eva_whatsapp_chat_enabled(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_empresa_id is not null and private.eva_patient_plan_flag(p_empresa_id, 'eva.whatsapp_cadastro_chat');
$$;
revoke all on function private.eva_whatsapp_chat_enabled(uuid) from public, anon, authenticated, service_role;

create function private.eva_whatsapp_chat_require_service()
returns void language plpgsql stable set search_path = '' as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_chat_denied' using errcode = '42501';
  end if;
end $$;
revoke all on function private.eva_whatsapp_chat_require_service() from public, anon, authenticated, service_role;

-- Evento sem dado pessoal para o Flow e o Supervisor (canal whatsapp).
create function private.eva_whatsapp_chat_event(p_session private.eva_whatsapp_chat_sessions, p_event text, p_payload jsonb default '{}'::jsonb)
returns void language sql security definer set search_path = '' as $$
  insert into public.eva_event_ledger(empresa_id, product_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_session.empresa_id,
    (select p.id from public.eva_products p where p.code = 'MOBIMEDICAL' limit 1),
    'whatsapp.chat.session', p_session.id, p_event,
    coalesce(p_payload, '{}'::jsonb) || jsonb_build_object(
      'channel', 'whatsapp', 'conversationId', p_session.conversation_id,
      'flow', p_session.flow, 'step', p_session.step),
    p_session.user_id);
$$;
revoke all on function private.eva_whatsapp_chat_event(private.eva_whatsapp_chat_sessions, text, jsonb) from public, anon, authenticated, service_role;

create function private.eva_whatsapp_chat_scrub_expired()
returns integer language plpgsql security definer set search_path = '' as $$
declare v_count integer;
begin
  delete from private.eva_whatsapp_chat_sealed_inputs where expires_at <= now();
  with expired as (
    select s.id from private.eva_whatsapp_chat_sessions s
     where s.status = 'ACTIVE' and s.expires_at <= now()
     order by s.expires_at limit 200 for update skip locked
  ) update private.eva_whatsapp_chat_sessions s set status = 'EXPIRED', full_name = null, birth_date = null,
      cpf_digits = null, dependents = '[]'::jsonb, draft_dependent = null, pin_pending_hash = null,
      otp_sha256 = null, challenge_id = null, updated_at = now()
    from expired e where s.id = e.id;
  get diagnostics v_count = row_count;
  return v_count;
end $$;
revoke all on function private.eva_whatsapp_chat_scrub_expired() from public, anon, authenticated, service_role;

-- Estado devolvido à Edge: nunca CPF, nascimento, hash ou código.
create function private.eva_whatsapp_chat_session_json(s private.eva_whatsapp_chat_sessions)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_holder boolean := false; v_pin boolean := false; v_registered boolean := false;
begin
  if s.user_id is not null then
    select private.eva_whatsapp_chat_phone(u.phone) = s.contact_phone into v_holder
      from auth.users u where u.id = s.user_id;
    v_pin := exists(select 1 from private.eva_patient_auth_accounts a where a.user_id = s.user_id and a.pin_hash is not null);
    v_registered := exists(select 1 from public.eva_identity_profiles i where i.user_id = s.user_id and i.status = 'active');
  end if;
  return jsonb_build_object(
    'id', s.id, 'flow', s.flow, 'step', s.step, 'returnStep', s.return_step, 'status', s.status,
    'invalidCount', s.invalid_count, 'fullName', s.full_name,
    'hasBirthDate', s.birth_date is not null, 'hasCpf', s.cpf_digits is not null,
    'dependents', coalesce((select jsonb_agg(jsonb_build_object('name', d->>'name')) from jsonb_array_elements(s.dependents) d), '[]'::jsonb),
    'draftDependentName', s.draft_dependent->>'name',
    'consentAccepted', s.consent_at is not null, 'pinPending', s.pin_pending_hash is not null,
    'registered', v_registered, 'holderPhone', coalesce(v_holder, false), 'pinConfigured', v_pin,
    'authorized', v_registered and (coalesce(v_holder, false) or coalesce(s.pin_verified_until > now(), false)),
    'pinLocked', s.pin_failures >= 5 or exists(select 1 from private.eva_patient_auth_accounts a
      where a.user_id = s.user_id and a.failed_pin_attempts >= 5), 'otpVerified', coalesce(s.otp_verified_at > now() - interval '10 minutes', false),
    'planCode', s.plan_code, 'checkoutStatus', s.checkout_status, 'paid', s.paid_at is not null);
end $$;
revoke all on function private.eva_whatsapp_chat_session_json(private.eva_whatsapp_chat_sessions) from public, anon, authenticated, service_role;

-- 4. Interceptação (webhook, antes de gravar a mensagem).
create function public.eva_whatsapp_chat_intercept_context(p_device_id uuid, p_contact text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_empresa uuid; s private.eva_whatsapp_chat_sessions;
begin
  perform private.eva_whatsapp_chat_require_service();
  select a.empresa_id into v_empresa from public.device_empresa_assignments a
   where a.device_id = p_device_id and a.released_at is null limit 1;
  if not private.eva_whatsapp_chat_enabled(v_empresa) then
    return jsonb_build_object('enabled', false);
  end if;
  select * into s from private.eva_whatsapp_chat_sessions cs
   where cs.empresa_id = v_empresa and cs.contact_phone = private.eva_whatsapp_chat_phone(p_contact)
     and cs.status = 'ACTIVE' and cs.expires_at > now()
   order by cs.updated_at desc limit 1;
  return jsonb_build_object('enabled', true, 'active', s.id is not null, 'step', s.step);
end $$;
revoke all on function public.eva_whatsapp_chat_intercept_context(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_intercept_context(uuid, text) to service_role;

create function public.eva_whatsapp_chat_seal(p_message_id uuid, p_kind text, p_value text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare m record;
begin
  perform private.eva_whatsapp_chat_require_service();
  select msg.id, msg.conversation_id, msg.role, c.empresa_id into m
    from public.messages msg join public.conversations c on c.id = msg.conversation_id
   where msg.id = p_message_id;
  if m.id is null or m.role <> 'user' or not private.eva_whatsapp_chat_enabled(m.empresa_id)
    or p_kind not in ('CPF','PIN','BIRTH_DATE','OTP')
    or coalesce(p_value, '') !~ '^[0-9/.-]{4,20}$' then
    return false;
  end if;
  -- Values nobody read are gone after 15 minutes, whatever the traffic.
  perform private.eva_whatsapp_chat_scrub_expired();
  insert into private.eva_whatsapp_chat_sealed_inputs(message_id, conversation_id, kind, value)
  values (m.id, m.conversation_id, p_kind, p_value)
  on conflict (message_id) do nothing;
  return true;
end $$;
revoke all on function public.eva_whatsapp_chat_seal(uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_seal(uuid, text, text) to service_role;

create function public.eva_whatsapp_chat_unseal(p_message_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v private.eva_whatsapp_chat_sealed_inputs;
begin
  perform private.eva_whatsapp_chat_require_service();
  delete from private.eva_whatsapp_chat_sealed_inputs where message_id = p_message_id returning * into v;
  if v.message_id is null or v.expires_at <= now() then return null; end if;
  return jsonb_build_object('kind', v.kind, 'value', v.value);
end $$;
revoke all on function public.eva_whatsapp_chat_unseal(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_unseal(uuid) to service_role;

-- 5. Sessão: leitura e gravação dos passos.
create function public.eva_whatsapp_chat_session_load(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare conv record; s private.eva_whatsapp_chat_sessions; v_phone text; v_phone_user uuid;
begin
  perform private.eva_whatsapp_chat_require_service();
  select c.id, c.empresa_id, c.contact_number into conv from public.conversations c where c.id = p_conversation_id;
  if conv.id is null or not private.eva_whatsapp_chat_enabled(conv.empresa_id) then
    return jsonb_build_object('enabled', false);
  end if;
  perform private.eva_whatsapp_chat_scrub_expired();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id;
  v_phone := private.eva_whatsapp_chat_phone(conv.contact_number);
  select i.user_id into v_phone_user from public.eva_identity_profiles i
   where i.eva_role = 'client' and i.status = 'active'
     and regexp_replace(coalesce(i.phone, ''), '[^0-9]', '', 'g') = v_phone
   limit 1;
  return jsonb_build_object('enabled', true,
    'session', case when s.id is null then null else private.eva_whatsapp_chat_session_json(s) end,
    'phoneHasAccount', v_phone_user is not null);
end $$;
revoke all on function public.eva_whatsapp_chat_session_load(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_session_load(uuid) to service_role;

-- Grava o passo. p_patch aceita só chaves conhecidas; CPF e nascimento são validados
-- aqui de novo. Devolve o estado e, para o CPF, o resultado da deduplicação.
create function public.eva_whatsapp_chat_session_save(p_conversation_id uuid, p_patch jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  conv record; s private.eva_whatsapp_chat_sessions; v_created boolean := false;
  v_today date := (now() at time zone 'America/Sao_Paulo')::date;
  v_key text; v_cpf text; v_name text; v_birth date; v_owner uuid; v_owner_phone text;
  v_cpf_status text; v_dep jsonb; v_phone text; v_check jsonb;
begin
  perform private.eva_whatsapp_chat_require_service();
  if p_patch is null or jsonb_typeof(p_patch) <> 'object' then
    raise exception 'whatsapp_chat_patch_invalid' using errcode = '22023';
  end if;
  for v_key in select jsonb_object_keys(p_patch) loop
    if v_key not in ('flow','step','returnStep','status','invalidCount','fullName','birthDate','cpf',
        'draftDependent','draftDependentCpf','addDependent','clearDependents','consentTextSha256','pinPendingSecret',
        'clearPinPending','planCode','checkoutStatus','touch','cancel','useExistingAccount','clearDraft') then
      raise exception 'whatsapp_chat_patch_invalid' using errcode = '22023';
    end if;
  end loop;
  select c.id, c.empresa_id, c.contact_number into conv from public.conversations c where c.id = p_conversation_id;
  if conv.id is null or not private.eva_whatsapp_chat_enabled(conv.empresa_id) then
    return jsonb_build_object('enabled', false);
  end if;

  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id for update;
  if s.id is null or s.status <> 'ACTIVE' then
    if s.id is not null then
      delete from private.eva_whatsapp_chat_sessions where id = s.id;
    end if;
    insert into private.eva_whatsapp_chat_sessions(empresa_id, conversation_id, contact_phone, flow, step)
    values (conv.empresa_id, conv.id, private.eva_whatsapp_chat_phone(conv.contact_number),
      coalesce(p_patch->>'flow', 'REGISTRATION'), coalesce(p_patch->>'step', 'ASK_NAME'))
    returning * into s;
    v_created := true;
  end if;

  if p_patch ? 'flow' then s.flow := p_patch->>'flow'; end if;
  if p_patch ? 'step' then s.step := p_patch->>'step'; end if;
  if p_patch ? 'returnStep' then s.return_step := nullif(p_patch->>'returnStep', ''); end if;
  if p_patch ? 'invalidCount' then s.invalid_count := least(greatest((p_patch->>'invalidCount')::integer, 0), 20); end if;
  if p_patch ? 'planCode' then s.plan_code := nullif(p_patch->>'planCode', ''); end if;
  if p_patch ? 'checkoutStatus' then
    s.checkout_status := nullif(p_patch->>'checkoutStatus', '');
    s.checkout_requested_at := now();
  end if;
  if p_patch ? 'touch' then
    s.last_inbound_at := now();
    s.expires_at := greatest(s.expires_at, now() + interval '3 days');
  end if;

  if p_patch ? 'fullName' then
    v_name := btrim(regexp_replace(coalesce(p_patch->>'fullName', ''), '\s+', ' ', 'g'));
    if char_length(v_name) not between 3 and 120 or v_name !~ '[[:alpha:]]' or v_name ~ '[0-9]' then
      raise exception 'whatsapp_chat_name_invalid' using errcode = '22023';
    end if;
    s.full_name := v_name;
  end if;

  if p_patch ? 'birthDate' then
    v_birth := (p_patch->>'birthDate')::date;
    if v_birth is null or v_birth < date '1900-01-01' or v_birth > v_today
      or v_birth > (v_today - interval '18 years')::date then
      raise exception 'whatsapp_chat_birth_date_invalid' using errcode = '22023';
    end if;
    s.birth_date := v_birth;
  end if;

  if p_patch ? 'cpf' then
    v_cpf := regexp_replace(coalesce(p_patch->>'cpf', ''), '[^0-9]', '', 'g');
    if not private.eva_clinic_valid_cpf(v_cpf) then
      raise exception 'whatsapp_chat_cpf_invalid' using errcode = '22023';
    end if;
    -- At most 5 CPF lookups per conversation in 24 hours (also across cancelled sessions):
    -- the chat must not become a way to find out who is a customer.
    if (select count(*) from public.eva_event_ledger e
         where e.empresa_id = s.empresa_id and e.aggregate_type = 'whatsapp.chat.session'
           and e.event_type = 'whatsapp.chat.cpf.checked'
           and e.payload->>'conversationId' = s.conversation_id::text
           and e.occurred_at > now() - interval '24 hours') >= 5 then
      raise exception 'whatsapp_chat_cpf_rate_limited' using errcode = '22023';
    end if;
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.cpf.checked');
    select i.user_id, private.eva_whatsapp_chat_phone(i.phone) into v_owner, v_owner_phone
      from public.eva_identity_profiles i where i.cpf_digits = v_cpf limit 1;
    if v_owner is null then
      s.cpf_digits := v_cpf;
      v_cpf_status := 'FREE';
    else
      -- CPF com conta: nunca guarda o CPF de novo; liga a sessão à conta. O celular do
      -- titular autoriza; outro celular só depois do PIN.
      s.cpf_digits := null;
      s.user_id := v_owner;
      s.pin_verified_until := null;
      v_cpf_status := case when v_owner_phone = s.contact_phone then 'SAME_PHONE_ACCOUNT' else 'OTHER_ACCOUNT' end;
    end if;
  end if;

  if coalesce((p_patch->>'clearDraft')::boolean, false) then
    s.full_name := null; s.birth_date := null; s.cpf_digits := null; s.draft_dependent := null;
    s.dependents := '[]'::jsonb; s.pin_pending_hash := null; s.consent_at := null;
  end if;

  if coalesce((p_patch->>'useExistingAccount')::boolean, false) then
    select i.user_id into v_owner from public.eva_identity_profiles i
     where i.eva_role = 'client' and i.status = 'active'
       and regexp_replace(coalesce(i.phone, ''), '[^0-9]', '', 'g') = s.contact_phone limit 1;
    if v_owner is not null then
      s.user_id := v_owner;
      s.full_name := null; s.birth_date := null; s.cpf_digits := null;
    end if;
  end if;

  if p_patch ? 'draftDependent' then
    if p_patch->'draftDependent' is null or jsonb_typeof(p_patch->'draftDependent') = 'null' then
      s.draft_dependent := null;
    else
      v_name := btrim(regexp_replace(coalesce(p_patch->'draftDependent'->>'name', ''), '\s+', ' ', 'g'));
      if char_length(v_name) not between 3 and 120 or v_name !~ '[[:alpha:]]' or v_name ~ '[0-9]' then
        raise exception 'whatsapp_chat_name_invalid' using errcode = '22023';
      end if;
      if p_patch->'draftDependent' ? 'birthDate' then
        v_birth := (p_patch->'draftDependent'->>'birthDate')::date;
        if v_birth is null or v_birth < date '1900-01-01' or v_birth > v_today then
          raise exception 'whatsapp_chat_birth_date_invalid' using errcode = '22023';
        end if;
      end if;
      -- O nascimento do dependente só é conferido; não é guardado.
      s.draft_dependent := jsonb_build_object('name', v_name);
    end if;
  end if;

  -- Dependente (regra do dono): CPF válido e celular sempre; o celular pode ser o do titular
  -- (menor sem celular). Primeiro o CPF vai para o rascunho; depois o celular fecha o dependente.
  if p_patch ? 'draftDependentCpf' then
    v_cpf := regexp_replace(coalesce(p_patch->>'draftDependentCpf', ''), '[^0-9]', '', 'g');
    if s.draft_dependent is null or not private.eva_clinic_valid_cpf(v_cpf) then
      raise exception 'whatsapp_chat_cpf_invalid' using errcode = '22023';
    end if;
    if v_cpf = s.cpf_digits
      or v_cpf = (select i.cpf_digits from public.eva_identity_profiles i where i.user_id = s.user_id)
      or exists(select 1 from jsonb_array_elements(s.dependents) d where d->>'cpf' = v_cpf) then
      raise exception 'whatsapp_chat_dependent_duplicate' using errcode = '22023';
    end if;
    if jsonb_array_length(s.dependents) >= 4 then
      raise exception 'whatsapp_chat_dependent_limit' using errcode = '22023';
    end if;
    s.draft_dependent := s.draft_dependent || jsonb_build_object('cpf', v_cpf);
  end if;

  if p_patch ? 'addDependent' then
    v_cpf := s.draft_dependent->>'cpf';
    if v_cpf is null then
      raise exception 'whatsapp_chat_cpf_invalid' using errcode = '22023';
    end if;
    v_phone := case when p_patch->'addDependent'->>'phone' = 'SAME' then s.contact_phone
      else p_patch->'addDependent'->>'phone' end;
    -- Mesma validação das RPCs de dependente do portal (20261028520000), quando já publicada.
    if to_regprocedure('public.eva_dependente_validar_cadastro(text,text)') is not null then
      execute 'select public.eva_dependente_validar_cadastro($1, $2)' into v_check using v_cpf, v_phone;
      if (v_check->>'ok')::boolean is not true then
        raise exception '%', coalesce(v_check->>'codigo', 'patient_dependent_phone_invalid') using errcode = '22023';
      end if;
      v_phone := v_check->>'telefone';
    else
      v_phone := regexp_replace(regexp_replace(coalesce(v_phone, ''), '[^0-9]', '', 'g'), '^0+', '');
      if v_phone = '' then
        raise exception 'patient_dependent_phone_required' using errcode = '22023';
      end if;
      if v_phone ~ '^55' and length(v_phone) > 11 then v_phone := substr(v_phone, 3); end if;
      v_phone := case
        when v_phone ~ '^[1-9]{2}9[0-9]{8}$' then '55' || v_phone
        when v_phone ~ '^[1-9]{2}[6-9][0-9]{7}$' then private.eva_br_mobile_ninth_digit('55' || v_phone)
      end;
      if v_phone is null then
        raise exception 'patient_dependent_phone_invalid' using errcode = '22023';
      end if;
    end if;
    v_dep := jsonb_build_object('name', s.draft_dependent->>'name', 'cpf', v_cpf, 'phone', v_phone);
    s.dependents := s.dependents || jsonb_build_array(v_dep);
    s.draft_dependent := null;
  end if;
  if coalesce((p_patch->>'clearDependents')::boolean, false) then
    s.dependents := '[]'::jsonb; s.draft_dependent := null;
  end if;

  if p_patch ? 'consentTextSha256' then
    if coalesce(p_patch->>'consentTextSha256', '') !~ '^[0-9a-f]{64}$' then
      raise exception 'whatsapp_chat_consent_invalid' using errcode = '22023';
    end if;
    s.consent_at := now();
    s.consent_text_sha256 := p_patch->>'consentTextSha256';
  end if;

  if p_patch ? 'pinPendingSecret' then
    if coalesce(p_patch->>'pinPendingSecret', '') !~ '^[0-9a-f]{64}$' then
      raise exception 'whatsapp_chat_pin_invalid' using errcode = '22023';
    end if;
    s.pin_pending_hash := extensions.crypt(p_patch->>'pinPendingSecret', extensions.gen_salt('bf', 10));
  end if;
  if coalesce((p_patch->>'clearPinPending')::boolean, false) then s.pin_pending_hash := null; end if;

  if coalesce((p_patch->>'cancel')::boolean, false) or p_patch->>'status' in ('CANCELLED','HUMAN','COMPLETED') then
    s.status := coalesce(case when coalesce((p_patch->>'cancel')::boolean, false) then 'CANCELLED' end, p_patch->>'status');
    s.full_name := null; s.birth_date := null; s.cpf_digits := null; s.draft_dependent := null;
    s.pin_pending_hash := null; s.otp_sha256 := null; s.challenge_id := null;
    if s.status <> 'COMPLETED' or s.paid_at is not null then s.dependents := '[]'::jsonb; end if;
  end if;

  update private.eva_whatsapp_chat_sessions set
    flow = s.flow, step = s.step, return_step = s.return_step, status = s.status,
    invalid_count = s.invalid_count, full_name = s.full_name, birth_date = s.birth_date,
    cpf_digits = s.cpf_digits, dependents = s.dependents, draft_dependent = s.draft_dependent,
    consent_at = s.consent_at, consent_text_sha256 = s.consent_text_sha256,
    pin_pending_hash = s.pin_pending_hash, challenge_id = s.challenge_id, user_id = s.user_id,
    pin_verified_until = s.pin_verified_until, otp_sha256 = s.otp_sha256,
    plan_code = s.plan_code, checkout_status = s.checkout_status,
    checkout_requested_at = s.checkout_requested_at, last_inbound_at = s.last_inbound_at,
    expires_at = s.expires_at, updated_at = now()
  where id = s.id returning * into s;

  if v_created then
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.session.started');
  end if;
  if p_patch ? 'consentTextSha256' then
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.consent.accepted',
      jsonb_build_object('consentVersion', 'portal-patient-registration-v2', 'consentTextSha256', s.consent_text_sha256));
  end if;
  if v_cpf_status in ('SAME_PHONE_ACCOUNT','OTHER_ACCOUNT') then
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.registration.existing_account',
      jsonb_build_object('samePhone', v_cpf_status = 'SAME_PHONE_ACCOUNT'));
  end if;
  if s.status = 'CANCELLED' and coalesce((p_patch->>'cancel')::boolean, false) then
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.session.cancelled');
  elsif s.status = 'HUMAN' and p_patch->>'status' = 'HUMAN' then
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.session.human_handoff');
  end if;
  if p_patch ? 'checkoutStatus' and s.checkout_status = 'CREATED' then
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.payment_link.created', jsonb_build_object('planCode', s.plan_code));
  end if;

  return jsonb_build_object('enabled', true, 'session', private.eva_whatsapp_chat_session_json(s), 'cpfStatus', v_cpf_status);
end $$;
revoke all on function public.eva_whatsapp_chat_session_save(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_session_save(uuid, jsonb) to service_role;

create function public.eva_whatsapp_chat_pin_pending_matches(p_conversation_id uuid, p_pin_secret text)
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  return s.pin_pending_hash is not null and coalesce(p_pin_secret, '') ~ '^[0-9a-f]{64}$'
    and extensions.crypt(p_pin_secret, s.pin_pending_hash) = s.pin_pending_hash;
end $$;
revoke all on function public.eva_whatsapp_chat_pin_pending_matches(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_pin_pending_matches(uuid, text) to service_role;

-- 6. Cadastro: reserva (desafio VERIFIED, como o portal depois do código) e conclusão.
create function public.eva_whatsapp_chat_registration_reserve(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s private.eva_whatsapp_chat_sessions; c private.eva_patient_self_registration_challenges;
  v_phone_hash text; v_cpf_hash text; v_ip_hash text; v_id uuid; v_existing uuid;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  if s.user_id is not null or s.full_name is null or s.birth_date is null or s.cpf_digits is null
    or s.consent_at is null or s.pin_pending_hash is null or s.contact_phone !~ '^55[0-9]{11}$'
    or not private.eva_clinic_valid_cpf(s.cpf_digits) then
    return jsonb_build_object('outcome', 'INCOMPLETE');
  end if;
  if not exists(select 1 from private.eva_patient_self_registration_active_route() r where r.empresa_id = s.empresa_id) then
    return jsonb_build_object('outcome', 'ROUTE_UNAVAILABLE');
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:cpf-digits:' || s.cpf_digits, 0));
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva-self-register:phone-digits:' || s.contact_phone, 0));
  if exists(select 1 from public.eva_identity_profiles i where i.cpf_digits = s.cpf_digits) then
    return jsonb_build_object('outcome', 'CPF_IN_USE');
  end if;
  if exists(select 1 from public.eva_identity_profiles i where regexp_replace(coalesce(i.phone, ''), '[^0-9]', '', 'g') = s.contact_phone) then
    return jsonb_build_object('outcome', 'PHONE_HAS_ACCOUNT');
  end if;
  -- Um usuário do Auth com este celular só é reaproveitado quando nasceu desta sessão
  -- (tentativa anterior que caiu antes de concluir).
  select u.id into v_existing from auth.users u
   where regexp_replace(coalesce(u.phone, ''), '[^0-9]', '', 'g') = s.contact_phone limit 1;
  if v_existing is not null and not exists(select 1 from auth.users u where u.id = v_existing
      and u.raw_app_meta_data->>'eva_whatsapp_chat_session_id' = s.id::text) then
    return jsonb_build_object('outcome', 'PHONE_HAS_ACCOUNT');
  end if;

  v_phone_hash := encode(extensions.digest('eva:whatsapp-chat:phone:' || s.contact_phone, 'sha256'), 'hex');
  v_cpf_hash := encode(extensions.digest('eva:whatsapp-chat:cpf:' || s.cpf_digits, 'sha256'), 'hex');
  v_ip_hash := encode(extensions.digest('eva:whatsapp-chat:conversation:' || s.conversation_id::text, 'sha256'), 'hex');

  if s.challenge_id is not null then
    select * into c from private.eva_patient_self_registration_challenges where id = s.challenge_id for update;
    if c.id is not null and c.status = 'VERIFIED' and c.expires_at > now() + interval '2 minutes'
      and c.phone = s.contact_phone and c.cpf_key_hash = v_cpf_hash then
      return jsonb_build_object('outcome', 'RESERVED', 'challengeId', c.id, 'phone', '+' || s.contact_phone,
        'fullName', s.full_name, 'existingUserId', v_existing, 'sessionId', s.id);
    end if;
  end if;
  -- Desafio vivo anterior do mesmo celular por este canal: expira antes de criar outro.
  update private.eva_patient_self_registration_challenges set status = 'EXPIRED', full_name = null, phone = null,
      cpf_key_hash = null, route_empresa_id = null, scrubbed_at = now(), updated_at = now()
   where phone_key_hash = v_phone_hash and status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED','NATIVE_PENDING');

  v_id := gen_random_uuid();
  insert into private.eva_patient_self_registration_challenges(
    id, challenge_sha256, full_name, phone, cpf_key_hash, phone_key_hash, request_ip_hash,
    consent_version, status, route_empresa_id, verified_at, expires_at)
  values (v_id, encode(extensions.digest(gen_random_uuid()::text || clock_timestamp()::text, 'sha256'), 'hex'),
    s.full_name, s.contact_phone, v_cpf_hash, v_phone_hash, v_ip_hash,
    'portal-patient-registration-v2', 'VERIFIED', s.empresa_id, now(), now() + interval '10 minutes');
  insert into private.eva_patient_self_registration_consents(challenge_id, consent_version, channel, accepted_at, request_ip_hash)
  values (v_id, 'portal-patient-registration-v2', 'WHATSAPP_CHAT', s.consent_at, v_ip_hash);
  update private.eva_whatsapp_chat_sessions set challenge_id = v_id, updated_at = now() where id = s.id;
  return jsonb_build_object('outcome', 'RESERVED', 'challengeId', v_id, 'phone', '+' || s.contact_phone,
    'fullName', s.full_name, 'existingUserId', v_existing, 'sessionId', s.id);
end $$;
revoke all on function public.eva_whatsapp_chat_registration_reserve(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_registration_reserve(uuid) to service_role;

create function public.eva_whatsapp_chat_registration_complete(p_conversation_id uuid, p_user_id uuid, p_pin_secret text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  s private.eva_whatsapp_chat_sessions; c private.eva_patient_self_registration_challenges;
  v_result jsonb; a private.eva_patient_auth_accounts; pv record; tv record;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) or s.challenge_id is null or p_user_id is null
    or coalesce(p_pin_secret, '') !~ '^[0-9a-f]{64}$' or s.pin_pending_hash is null
    or extensions.crypt(p_pin_secret, s.pin_pending_hash) <> s.pin_pending_hash then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  select * into c from private.eva_patient_self_registration_challenges where id = s.challenge_id for update;
  if c.id is null or c.status <> 'VERIFIED' or c.expires_at <= now() then
    return jsonb_build_object('outcome', 'EXPIRED');
  end if;
  -- A mesma função do portal cria perfil, papel e identidade (com o CPF) e fecha o consentimento.
  v_result := public.eva_patient_self_registration_bind_account(c.id, p_user_id, s.cpf_digits, c.cpf_key_hash, c.phone_key_hash);
  if v_result->>'outcome' is distinct from 'COMPLETED' then
    raise exception 'whatsapp_chat_registration_binding_failed' using errcode = 'P0001';
  end if;
  insert into private.eva_patient_auth_accounts(user_id, empresa_id) values (p_user_id, s.empresa_id)
  on conflict (user_id) do nothing;
  -- Mesmo hash do PIN do portal (account_pin_set).
  update private.eva_patient_auth_accounts set pin_hash = extensions.crypt(p_pin_secret, extensions.gen_salt('bf', 10)),
      pin_set_at = clock_timestamp(), pin_version = pin_version + 1, failed_pin_attempts = 0
   where user_id = p_user_id returning * into a;
  perform private.eva_patient_auth_record(p_user_id, s.empresa_id, 'account_pin_set', p_user_id, a.pin_version);
  -- Política e Termos vigentes (os do link mostrado no chat), com versão e SHA-256.
  select * into pv from private.eva_patient_privacy_policy_versions where effective_at <= now() order by effective_at desc, version_id desc limit 1;
  if pv.version_id is not null then
    insert into private.eva_patient_privacy_acceptances(user_id, version_id, content_sha256, channel)
    values (p_user_id, pv.version_id, pv.content_sha256, 'WHATSAPP_CHAT') on conflict (user_id, version_id) do nothing;
  end if;
  select * into tv from private.eva_patient_terms_versions where effective_at <= now() order by effective_at desc, version_id desc limit 1;
  if tv.version_id is not null then
    insert into private.eva_patient_terms_acceptances(user_id, version_id, content_sha256, channel)
    values (p_user_id, tv.version_id, tv.content_sha256, 'WHATSAPP_CHAT') on conflict (user_id, version_id) do nothing;
  end if;
  update private.eva_whatsapp_chat_sessions set user_id = p_user_id, full_name = null, birth_date = null, cpf_digits = null,
      pin_pending_hash = null, challenge_id = null, pin_failures = 0, flow = 'CHECKOUT', step = 'REGISTERED',
      expires_at = now() + interval '7 days', updated_at = now()
   where id = s.id returning * into s;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.registration.completed',
    jsonb_build_object('consentVersion', 'portal-patient-registration-v2', 'consentTextSha256', s.consent_text_sha256,
      'privacyVersion', pv.version_id, 'termsVersion', tv.version_id, 'dependents', jsonb_array_length(s.dependents)));
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.pin.created');
  return jsonb_build_object('outcome', 'COMPLETED', 'userId', p_user_id, 'privacyVersion', pv.version_id, 'termsVersion', tv.version_id);
end $$;
revoke all on function public.eva_whatsapp_chat_registration_complete(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_registration_complete(uuid, uuid, text) to service_role;

-- 7. PIN para ações sensíveis, código (OTP) e redefinição.
create function public.eva_whatsapp_chat_pin_verify(p_conversation_id uuid, p_pin_secret text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; a private.eva_patient_auth_accounts;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or s.user_id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  -- The failure count lives on the account (the same column as the portal), not on the
  -- chat session: cancelling and starting again never gives more attempts. Five failures
  -- lock until the PIN is reset by the code sent to the holder's WhatsApp.
  select * into a from private.eva_patient_auth_accounts where user_id = s.user_id for update;
  if a.pin_hash is null then return jsonb_build_object('outcome', 'NO_PIN'); end if;
  if a.failed_pin_attempts >= 5 or s.pin_failures >= 5 then return jsonb_build_object('outcome', 'LOCKED'); end if;
  if coalesce(p_pin_secret, '') ~ '^[0-9a-f]{64}$' and extensions.crypt(p_pin_secret, a.pin_hash) = a.pin_hash then
    update private.eva_patient_auth_accounts set failed_pin_attempts = 0 where user_id = a.user_id;
    update private.eva_whatsapp_chat_sessions set pin_failures = 0, pin_verified_until = now() + interval '15 minutes', updated_at = now()
     where id = s.id returning * into s;
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.pin.verified');
    return jsonb_build_object('outcome', 'OK');
  end if;
  update private.eva_patient_auth_accounts set failed_pin_attempts = least(failed_pin_attempts + 1, 5)
   where user_id = a.user_id returning * into a;
  update private.eva_whatsapp_chat_sessions set pin_failures = least(pin_failures + 1, 5), pin_verified_until = null, updated_at = now()
   where id = s.id returning * into s;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.pin.failed', jsonb_build_object('failures', a.failed_pin_attempts));
  return jsonb_build_object('outcome', case when a.failed_pin_attempts >= 5 then 'LOCKED' else 'WRONG' end,
    'remaining', 5 - a.failed_pin_attempts);
end $$;
revoke all on function public.eva_whatsapp_chat_pin_verify(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_pin_verify(uuid, text) to service_role;

-- Regra do dono: o WhatsApp do cadastro é o número seguro; por ele nada pede código nem PIN.
-- O código só existe para quem fala de OUTRO número: vai para o WhatsApp cadastrado e é
-- digitado nesta conversa. Devolve o código e o destino à Edge, que envia sem gravar o texto.
create function public.eva_whatsapp_chat_otp_issue(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_code text; v_holder boolean; v_destination text;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or s.user_id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  select private.eva_whatsapp_chat_phone(u.phone) = s.contact_phone, regexp_replace(coalesce(u.phone, ''), '[^0-9]', '', 'g')
    into v_holder, v_destination from auth.users u where u.id = s.user_id;
  if coalesce(v_holder, false) then return jsonb_build_object('outcome', 'HOLDER_PHONE'); end if;
  if coalesce(v_destination, '') !~ '^[0-9]{12,15}$' then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  if s.otp_window_started_at is null or s.otp_window_started_at <= now() - interval '1 hour' then
    s.otp_window_started_at := now(); s.otp_issued_count := 0;
  end if;
  if s.otp_issued_count >= 3 then return jsonb_build_object('outcome', 'RATE_LIMITED'); end if;
  v_code := lpad(((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
  update private.eva_whatsapp_chat_sessions set
      otp_sha256 = encode(extensions.digest(s.id::text || ':' || v_code, 'sha256'), 'hex'),
      otp_expires_at = now() + interval '10 minutes', otp_attempts = 0, otp_verified_at = null,
      otp_window_started_at = s.otp_window_started_at, otp_issued_count = s.otp_issued_count + 1, updated_at = now()
   where id = s.id returning * into s;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.otp.issued');
  return jsonb_build_object('outcome', 'ISSUED', 'code', v_code, 'destination', '+' || v_destination,
    'destinationHint', right(v_destination, 4));
end $$;
revoke all on function public.eva_whatsapp_chat_otp_issue(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_otp_issue(uuid) to service_role;

create function public.eva_whatsapp_chat_otp_verify(p_conversation_id uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or s.otp_sha256 is null or s.otp_expires_at <= now() then
    return jsonb_build_object('outcome', 'EXPIRED');
  end if;
  if s.otp_attempts >= 5 then return jsonb_build_object('outcome', 'LOCKED'); end if;
  if coalesce(p_code, '') ~ '^[0-9]{6}$'
    and encode(extensions.digest(s.id::text || ':' || p_code, 'sha256'), 'hex') = s.otp_sha256 then
    -- The code from the registered WhatsApp is as good as the PIN for 15 minutes.
    update private.eva_whatsapp_chat_sessions set otp_sha256 = null, otp_expires_at = null, otp_attempts = 0,
        otp_verified_at = now(), pin_verified_until = now() + interval '15 minutes', updated_at = now()
     where id = s.id returning * into s;
    perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.otp.verified');
    return jsonb_build_object('outcome', 'OK');
  end if;
  update private.eva_whatsapp_chat_sessions set otp_attempts = otp_attempts + 1, updated_at = now()
   where id = s.id returning * into s;
  return jsonb_build_object('outcome', case when s.otp_attempts >= 5 then 'LOCKED' else 'WRONG' end);
end $$;
revoke all on function public.eva_whatsapp_chat_otp_verify(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_otp_verify(uuid, text) to service_role;

-- Novo PIN: pelo número seguro direto; de outro número, só depois do código enviado ao número
-- cadastrado. Mesmo hash e mesmos efeitos do portal (dispositivos revogados, aviso de
-- segurança, trilha account_pin_reset). A credencial nativa (senha do Auth derivada no
-- servidor) não muda: ela não depende do PIN.
create function public.eva_whatsapp_chat_pin_reset(p_conversation_id uuid, p_pin_secret text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; a private.eva_patient_auth_accounts; v_holder boolean;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  select private.eva_whatsapp_chat_phone(u.phone) = s.contact_phone into v_holder from auth.users u where u.id = s.user_id;
  if s.id is null or s.user_id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id)
    or (not coalesce(v_holder, false)
        and (s.otp_verified_at is null or s.otp_verified_at <= now() - interval '10 minutes'))
    or coalesce(p_pin_secret, '') !~ '^[0-9a-f]{64}$' or s.pin_pending_hash is null
    or extensions.crypt(p_pin_secret, s.pin_pending_hash) <> s.pin_pending_hash then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  update private.eva_patient_auth_accounts set pin_hash = extensions.crypt(p_pin_secret, extensions.gen_salt('bf', 10)),
      pin_set_at = clock_timestamp(), pin_version = pin_version + 1, failed_pin_attempts = 0
   where user_id = s.user_id returning * into a;
  if a.user_id is null then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  update private.eva_patient_auth_devices set revoked_at = now(), ciphertext = null, pin_hash = null,
      unlocked_until = now(), version = version + 1
   where user_id = s.user_id and revoked_at is null;
  perform private.eva_patient_auth_record(s.user_id, a.empresa_id, 'account_pin_reset', s.user_id, a.pin_version);
  perform private.eva_patient_auth_queue_notice(s.user_id, a.empresa_id, 'PIN_RESET');
  update private.eva_whatsapp_chat_sessions set pin_pending_hash = null, otp_verified_at = null, pin_failures = 0,
      pin_verified_until = now() + interval '15 minutes', updated_at = now()
   where id = s.id returning * into s;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.pin.reset');
  return jsonb_build_object('outcome', 'OK');
end $$;
revoke all on function public.eva_whatsapp_chat_pin_reset(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_pin_reset(uuid, text) to service_role;

-- 8. Sessão nativa do titular para usar as Edges/RPCs do portal (pagamento, degustação).
create function public.eva_whatsapp_chat_native_context(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; a private.eva_patient_auth_accounts; v jsonb; v_phone text;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  v := private.eva_whatsapp_chat_session_json(s);
  if (v->>'authorized')::boolean is not true then return jsonb_build_object('outcome', 'NOT_AUTHORIZED'); end if;
  select * into a from private.eva_patient_auth_accounts where user_id = s.user_id;
  if a.user_id is null or not private.eva_patient_auth_eligible(s.user_id) or not private.eva_patient_auth_scoped(s.user_id, a.empresa_id) then
    return jsonb_build_object('outcome', 'NOT_ELIGIBLE');
  end if;
  select regexp_replace(u.phone, '[^0-9]', '', 'g') into v_phone from auth.users u where u.id = s.user_id;
  return jsonb_build_object('outcome', 'READY', 'userId', s.user_id, 'phone', '+' || v_phone,
    'credentialVersion', greatest(a.native_credential_version, 1), 'needsCredential', a.native_credential_version = 0);
end $$;
revoke all on function public.eva_whatsapp_chat_native_context(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_native_context(uuid) to service_role;

-- Depois de a Edge gravar no Auth a credencial nativa v1 (mesma fórmula do BFF), marca a versão.
create function public.eva_whatsapp_chat_native_credential_mark(p_conversation_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.user_id is null then return false; end if;
  update private.eva_patient_auth_accounts set native_credential_version = 1
   where user_id = s.user_id and native_credential_version = 0;
  return true;
end $$;
revoke all on function public.eva_whatsapp_chat_native_credential_mark(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_native_credential_mark(uuid) to service_role;

-- Dispositivo de 10 minutos para a sessão nativa recém-aberta pela Edge. Sem código
-- verificado (otp_verified_at = epoch): não serve para trocar PIN pelo portal.
create function public.eva_whatsapp_chat_device_open(p_conversation_id uuid, p_native_session_id uuid, p_token_hash text, p_proof_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v jsonb;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  v := private.eva_whatsapp_chat_session_json(s);
  if (v->>'authorized')::boolean is not true
    or coalesce(p_token_hash, '') !~ '^[0-9a-f]{64}$' or coalesce(p_proof_hash, '') !~ '^[0-9a-f]{64}$'
    or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id = s.user_id)
    or not exists(select 1 from auth.sessions x where x.id = p_native_session_id and x.user_id = s.user_id
        and x.created_at > now() - interval '2 minutes' and (x.not_after is null or x.not_after > now()))
    or exists(select 1 from private.eva_patient_auth_devices d where d.native_session_id = p_native_session_id) then
    return jsonb_build_object('outcome', 'REFUSED');
  end if;
  insert into private.eva_patient_auth_devices(token_hash, user_id, native_session_id, proof_hash, otp_verified_at, unlocked_until, expires_at)
  values (p_token_hash, s.user_id, p_native_session_id, p_proof_hash, 'epoch'::timestamptz, now() + interval '10 minutes', now() + interval '15 minutes');
  return jsonb_build_object('outcome', 'OPEN');
end $$;
revoke all on function public.eva_whatsapp_chat_device_open(uuid, uuid, text, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_device_open(uuid, uuid, text, text) to service_role;

create function public.eva_whatsapp_chat_device_close(p_conversation_id uuid, p_token_hash text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id;
  if s.user_id is null then return false; end if;
  update private.eva_patient_auth_devices set revoked_at = now(), unlocked_until = now(), version = version + 1
   where token_hash = p_token_hash and user_id = s.user_id and revoked_at is null;
  return found;
end $$;
revoke all on function public.eva_whatsapp_chat_device_close(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_device_close(uuid, text) to service_role;

-- CPFs dos dependentes, só para o pedido do plano (eva-patient-plan-checkout, igual ao portal).
create function public.eva_whatsapp_chat_checkout_input(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v jsonb;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then return jsonb_build_object('outcome', 'UNAVAILABLE'); end if;
  v := private.eva_whatsapp_chat_session_json(s);
  if (v->>'authorized')::boolean is not true or s.plan_code is null then return jsonb_build_object('outcome', 'NOT_AUTHORIZED'); end if;
  return jsonb_build_object('outcome', 'READY', 'planCode', s.plan_code,
    'dependentCpfs', coalesce((select jsonb_agg(d->>'cpf' order by n) from jsonb_array_elements(s.dependents) with ordinality x(d, n)), '[]'::jsonb),
    'dependentPhones', coalesce((select jsonb_agg(d->>'phone' order by n) from jsonb_array_elements(s.dependents) with ordinality x(d, n)), '[]'::jsonb));
end $$;
revoke all on function public.eva_whatsapp_chat_checkout_input(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_checkout_input(uuid) to service_role;

-- Planos que o chat mostra: os mesmos termos aprovados que o portal cobra (tabela única).
-- Empresa fica fora: 5 ou mais vidas vão para um consultor; 1 a 4 vidas, pelo portal.
create function public.eva_whatsapp_chat_plan_options(p_conversation_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare conv record;
begin
  perform private.eva_whatsapp_chat_require_service();
  select c.id, c.empresa_id into conv from public.conversations c where c.id = p_conversation_id;
  if conv.id is null or not private.eva_whatsapp_chat_enabled(conv.empresa_id) then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('planCode', t.plan_code, 'amountCents', t.amount_cents, 'totalLives', t.total_lives)
             order by t.total_lives, t.amount_cents)
      from private.eva_patient_plan_offer_terms t
      join public.eva_products p on p.id = t.product_id and p.code = 'MOBIMEDICAL'
     where t.empresa_id = conv.empresa_id
       and t.plan_code in ('INDIVIDUAL','DUAL','FAMILY','FAMILY_PLUS_1','FAMILY_PLUS_2')
       and (t.plan_code not like 'FAMILY_PLUS%' or private.eva_patient_plan_flag(conv.empresa_id, 'eva.patient_plan_family_extra'))
  ), '[]'::jsonb);
end $$;
revoke all on function public.eva_whatsapp_chat_plan_options(uuid) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_plan_options(uuid) to service_role;

-- 9. Pagamento confirmado: quando o benefício pago nasce (mesmo recebimento que libera o
-- acesso no portal), marca a sessão do chat. Nunca bloqueia o recebimento.
create function private.eva_whatsapp_chat_on_entitlement_received()
returns trigger language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions;
begin
  begin
    for s in
      select cs.* from public.eva_clinic_entitlements ent
        join public.eva_client_auth_links l on l.empresa_id = ent.empresa_id and l.client_id = ent.client_id and l.status = 'ACTIVE'
        join private.eva_whatsapp_chat_sessions cs on cs.user_id = l.user_id and cs.empresa_id = ent.empresa_id
       where ent.id = new.entitlement_id and cs.checkout_status is not null and cs.paid_at is null
         and private.eva_whatsapp_chat_enabled(cs.empresa_id)
    loop
      update private.eva_whatsapp_chat_sessions set paid_at = now(), step = 'PAID', flow = 'MENU',
          dependents = '[]'::jsonb, updated_at = now()
       where id = s.id returning * into s;
      perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.payment.confirmed', jsonb_build_object('planCode', s.plan_code));
    end loop;
  exception when others then
    raise warning 'whatsapp_chat_payment_mark_failed';
  end;
  return new;
end $$;
revoke all on function private.eva_whatsapp_chat_on_entitlement_received() from public, anon, authenticated, service_role;
create trigger eva_whatsapp_chat_payment_confirmed
  after insert on private.eva_clinic_received_entitlements
  for each row execute function private.eva_whatsapp_chat_on_entitlement_received();

-- 10. Follow-up: retomar o passo de quem sumiu e dar as boas-vindas a quem pagou.
-- O followup-engine aplica janela, teto do chip, opt-out, bloqueio e CANCELADO.
create function public.eva_whatsapp_chat_followup_candidates(p_limit integer default 50)
returns table(session_id uuid, conversation_id uuid, empresa_id uuid, kind text, step text)
language plpgsql security definer set search_path = '' as $$
begin
  perform private.eva_whatsapp_chat_require_service();
  perform private.eva_whatsapp_chat_scrub_expired();
  return query
    select s.id, s.conversation_id, s.empresa_id, 'WELCOME'::text, s.step
      from private.eva_whatsapp_chat_sessions s
     where s.paid_at is not null and s.welcome_sent_at is null and s.paid_at > now() - interval '2 days'
       and private.eva_whatsapp_chat_enabled(s.empresa_id)
    union all
    select s.id, s.conversation_id, s.empresa_id, 'RESUME'::text, s.step
      from private.eva_whatsapp_chat_sessions s
     where s.status = 'ACTIVE' and s.flow in ('REGISTRATION','CHECKOUT') and s.paid_at is null
       and s.step not in ('AWAITING_PAYMENT','REGISTERED') and s.expires_at > now()
       and s.created_at > now() - interval '3 days'
       and ((s.resume_count = 0 and s.last_inbound_at < now() - interval '2 hours')
         or (s.resume_count = 1 and s.last_inbound_at < now() - interval '24 hours'
             and s.last_resume_at < now() - interval '20 hours'))
       and private.eva_whatsapp_chat_enabled(s.empresa_id)
     limit least(greatest(coalesce(p_limit, 50), 1), 200);
end $$;
revoke all on function public.eva_whatsapp_chat_followup_candidates(integer) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_followup_candidates(integer) to service_role;

-- Marca antes de enviar (no máximo uma vez): devolve false se outro ciclo já marcou.
create function public.eva_whatsapp_chat_followup_mark(p_session_id uuid, p_kind text)
returns boolean language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions;
begin
  perform private.eva_whatsapp_chat_require_service();
  if p_kind = 'WELCOME' then
    update private.eva_whatsapp_chat_sessions set welcome_sent_at = now(), updated_at = now()
     where id = p_session_id and paid_at is not null and welcome_sent_at is null returning * into s;
    if s.id is not null then perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.welcome.sent'); end if;
  elsif p_kind = 'RESUME' then
    update private.eva_whatsapp_chat_sessions set resume_count = resume_count + 1, last_resume_at = now(), updated_at = now()
     where id = p_session_id and status = 'ACTIVE' and resume_count < 2 returning * into s;
    if s.id is not null then perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.session.resumed', jsonb_build_object('attempt', s.resume_count)); end if;
  end if;
  return s.id is not null;
end $$;
revoke all on function public.eva_whatsapp_chat_followup_mark(uuid, text) from public, anon, authenticated;
grant execute on function public.eva_whatsapp_chat_followup_mark(uuid, text) to service_role;

notify pgrst, 'reload schema';
commit;
