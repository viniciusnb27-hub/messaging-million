-- Troca de número com código duplo (Trem 47, F3, bloco E2 do escopo; regra do dono 29/10).
--
-- Número seguro = WhatsApp confirmado. Ele só muda com prova dos dois lados:
-- * Pelo portal (sessão do paciente aberta e destravada pelo PIN neste aparelho): um código
--   vai ao número antigo (o seguro) e outro ao novo; os dois são digitados no portal.
-- * Pelo WhatsApp cadastrado (a conversa vem do número seguro): o PIN antes, se a conta tiver
--   PIN; depois um código vai ao número novo e é digitado NESTA conversa (a do antigo).
-- * Concluída a troca: Auth (auth.users.phone confirmado) e o perfil passam ao número novo,
--   os outros aparelhos do portal saem, e um aviso vai aos DOIS números. O registro guarda
--   canal, quem e quando (private.eva_phone_change_requests + evento no eva_event_ledger, sem
--   número nem código).
-- * Número digitado por outra pessoa (admin, benefício de colaborador) não vira seguro sem o
--   código do dono do número: private.eva_phone_unverified marca esse número, e
--   private.eva_phone_safe o ignora até uma confirmação por código.
-- * Vale para pacientes e para usuários da EVA (subject_kind PATIENT ou EVA_USER), pelo mesmo
--   núcleo.
--
-- Tudo atrás da flag eva.troca_numero_otp_duplo, DESLIGADA. Desligada: nenhuma troca começa,
-- o chat decide o número seguro exatamente como hoje e nada é enviado. Os envios (código e
-- aviso) passam pela faixa transacional 1:1 da F7 com o motivo troca_numero (a Edge consulta
-- public.eva_whatsapp_transactional_gate); sem a faixa liberada, nada sai.
begin;

-- dono: Diretoria liga por empresa depois de um teste real acompanhado (portal e WhatsApp).
insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.troca_numero_otp_duplo',false)
on conflict(flag_key) do nothing;

-- O chat ganha o fluxo PHONE_CHANGE (só amplia a lista; nenhuma linha muda).
alter table private.eva_whatsapp_chat_sessions drop constraint eva_whatsapp_chat_sessions_flow_check;
alter table private.eva_whatsapp_chat_sessions add constraint eva_whatsapp_chat_sessions_flow_check
  check (flow in ('REGISTRATION','CHECKOUT','PIN_VERIFY','PIN_RESET','MENU','PHONE_CHANGE'));

-- ── Números que outra pessoa digitou (ainda não provados pelo dono) ─────────────────────────
create table private.eva_phone_unverified (
  user_id uuid not null references auth.users(id) on delete cascade,
  phone text not null check (phone ~ '^[0-9]{10,15}$'),
  set_by uuid references auth.users(id) on delete set null,
  source text not null check (source in ('ADMIN_EDIT','COLLABORATOR_BENEFIT')),
  set_at timestamptz not null default clock_timestamp(),
  primary key (user_id, phone)
);
alter table private.eva_phone_unverified enable row level security;
create policy eva_phone_unverified_no_direct_access on private.eva_phone_unverified
  for all using (false) with check (false);
revoke all on private.eva_phone_unverified from public,anon,authenticated,service_role;

-- ── Pedidos de troca (canal, quem, quando) ──────────────────────────────────────────────────
create table private.eva_phone_change_requests (
  id uuid primary key default gen_random_uuid(),
  token_hash text not null unique check (token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid references public.crm_empresas(id) on delete restrict,
  subject_kind text not null check (subject_kind in ('PATIENT','EVA_USER')),
  channel text not null check (channel in ('PORTAL','WHATSAPP')),
  chat_session_id uuid,
  chat_token text check (chat_token is null or chat_token ~ '^[0-9a-f]{64}$'),
  device_hash text check (device_hash is null or device_hash ~ '^[0-9a-f]{64}$'),
  old_phone text not null check (old_phone ~ '^55[0-9]{10,11}$'),
  new_phone text not null check (new_phone ~ '^55[1-9][0-9]9[0-9]{8}$'),
  -- PORTAL: HMAC do BFF (pepper, token:código) dos dois códigos. WHATSAPP: só o do novo, sha256(id:código).
  old_otp_hash text check (old_otp_hash is null or old_otp_hash ~ '^[0-9a-f]{64}$'),
  new_otp_hash text not null check (new_otp_hash ~ '^[0-9a-f]{64}$'),
  pin_checked boolean not null default false,
  attempts integer not null default 0 check (attempts between 0 and 5),
  status text not null default 'REQUESTED' check (status in ('REQUESTED','COMPLETED','EXPIRED','CANCELED','LOCKED')),
  requested_by uuid references auth.users(id) on delete set null,
  ip_hash text check (ip_hash is null or ip_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null default clock_timestamp() + interval '10 minutes',
  completed_at timestamptz,
  check (old_phone <> new_phone),
  check ((channel = 'PORTAL') = (old_otp_hash is not null)),
  check ((status = 'COMPLETED') = (completed_at is not null))
);
create index eva_phone_change_requests_user_idx on private.eva_phone_change_requests(user_id, created_at desc);
create unique index eva_phone_change_requests_one_open
  on private.eva_phone_change_requests(user_id) where status = 'REQUESTED';
alter table private.eva_phone_change_requests enable row level security;
create policy eva_phone_change_requests_no_direct_access on private.eva_phone_change_requests
  for all using (false) with check (false);
revoke all on private.eva_phone_change_requests from public,anon,authenticated,service_role;

-- Cada envio (código ao antigo, código ao novo, aviso aos dois), uma vez cada.
create table private.eva_phone_change_deliveries (
  request_id uuid not null references private.eva_phone_change_requests(id) on delete cascade,
  target text not null check (target in ('CODE_OLD','CODE_NEW','NOTICE_OLD','NOTICE_NEW')),
  status text not null default 'PENDING' check (status in ('PENDING','SENDING','SENT','FAILED')),
  outbox_id uuid,
  created_at timestamptz not null default clock_timestamp(),
  finished_at timestamptz,
  primary key (request_id, target)
);
alter table private.eva_phone_change_deliveries enable row level security;
create policy eva_phone_change_deliveries_no_direct_access on private.eva_phone_change_deliveries
  for all using (false) with check (false);
revoke all on private.eva_phone_change_deliveries from public,anon,authenticated,service_role;

-- ── Núcleo ──────────────────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê auth.users, perfis e as marcas private; sem EXECUTE para a API.
create function private.eva_phone_change_enabled(p_user uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p_user is not null and exists(
    select 1 from (
      select a.empresa_id from private.eva_patient_auth_accounts a where a.user_id = p_user
      union select m.empresa_id from public.crm_empresa_members m where m.user_id = p_user and m.active
    ) e where e.empresa_id is not null and private.eva_patient_plan_flag(e.empresa_id, 'eva.troca_numero_otp_duplo'));
$$;
revoke all on function private.eva_phone_change_enabled(uuid) from public,anon,authenticated,service_role;

-- O número seguro: o do Auth confirmado; senão o do perfil, desde que ninguém mais o tenha
-- digitado sem prova (private.eva_phone_unverified). Dígitos com 55 e 9º dígito.
-- SECURITY DEFINER (justificativa): lê auth.users e perfis; sem EXECUTE para a API.
create function private.eva_phone_safe(p_user uuid)
returns text language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select nullif(private.eva_whatsapp_chat_phone(u.phone), '') from auth.users u
      where u.id = p_user and u.phone_confirmed_at is not null and nullif(u.phone, '') is not null),
    (select nullif(private.eva_whatsapp_chat_phone(i.phone), '') from public.eva_identity_profiles i
      where i.user_id = p_user and i.status = 'active' and nullif(i.phone, '') is not null
        and not exists(select 1 from private.eva_phone_unverified x
          where x.user_id = p_user and x.phone = private.eva_whatsapp_chat_phone(i.phone))));
$$;
revoke all on function private.eva_phone_safe(uuid) from public,anon,authenticated,service_role;

-- Flag ligada: o chat usa o número seguro acima (Auth primeiro, sem número digitado por
-- outro). Desligada: a regra de 20261029480100 (perfil, Auth como reserva), mas nunca um número
-- que outra pessoa digitou (eva_phone_unverified) nem um telefone do Auth sem confirmação.
-- SECURITY DEFINER (justificativa): lê o telefone em public.eva_identity_profiles e auth.users, fora do alcance de quem chama; só funções do chat a usam; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function private.eva_whatsapp_chat_user_phone(p_user_id uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when private.eva_phone_change_enabled(p_user_id) then private.eva_phone_safe(p_user_id)
  else coalesce(
    (select nullif(regexp_replace(coalesce(i.phone, ''), '[^0-9]', '', 'g'), '')
       from public.eva_identity_profiles i where i.user_id = p_user_id and i.status = 'active'
        and not exists(select 1 from private.eva_phone_unverified x
          where x.user_id = p_user_id and x.phone = private.eva_whatsapp_chat_phone(i.phone)) limit 1),
    (select nullif(regexp_replace(coalesce(u.phone, ''), '[^0-9]', '', 'g'), '')
       from auth.users u where u.id = p_user_id and u.phone_confirmed_at is not null)) end;
$$;
revoke all on function private.eva_whatsapp_chat_user_phone(uuid) from public, anon, authenticated, service_role;

-- Número já usado por outra conta (Auth ou perfil, com ou sem 55).
-- SECURITY DEFINER (justificativa): lê auth.users e perfis de outras contas; sem EXECUTE para a API.
create function private.eva_phone_change_in_use(p_user uuid, p_phone text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from auth.users u where u.id <> p_user and nullif(u.phone, '') is not null
      and private.eva_whatsapp_chat_phone(u.phone) = p_phone)
    or exists(select 1 from public.eva_identity_profiles i where i.user_id <> p_user and nullif(i.phone, '') is not null
      and private.eva_whatsapp_chat_phone(i.phone) = p_phone);
$$;
revoke all on function private.eva_phone_change_in_use(uuid,text) from public,anon,authenticated,service_role;

-- Abre um pedido. Devolve {state} e, quando aberto, o pedido. Nunca devolve número completo.
-- SECURITY DEFINER (justificativa): grava em private e lê Auth/perfis; sem EXECUTE para a API,
-- só as RPCs service_role abaixo chamam.
create function private.eva_phone_change_open(
  p_user uuid, p_channel text, p_token_hash text, p_new_phone text, p_old_otp_hash text, p_new_otp_hash text,
  p_pin_checked boolean, p_chat_session uuid, p_device_hash text, p_ip_hash text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_old text; v_new text := private.eva_whatsapp_chat_phone(p_new_phone); r private.eva_phone_change_requests;
  v_empresa uuid; v_kind text;
begin
  if not private.eva_phone_change_enabled(p_user) then return jsonb_build_object('state','disabled'); end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('phone-change:'||p_user::text, 0));
  v_old := private.eva_phone_safe(p_user);
  if v_old is null then return jsonb_build_object('state','no_safe_phone'); end if;
  -- PIN criado ou redefinido nas últimas 24 h (inclusive pelo "esqueci o PIN" do número
  -- cadastrado): nenhuma troca. Celular roubado e destravado não troca PIN e número de uma vez.
  if exists(select 1 from private.eva_patient_auth_accounts a
      where a.user_id = p_user and a.pin_set_at > now() - interval '24 hours') then
    return jsonb_build_object('state','pin_recent'); end if;
  if coalesce(v_new, '') !~ '^55[1-9][0-9]9[0-9]{8}$' then return jsonb_build_object('state','phone_invalid'); end if;
  if v_new = v_old then return jsonb_build_object('state','same_phone'); end if;
  if private.eva_phone_change_in_use(p_user, v_new) then return jsonb_build_object('state','phone_in_use'); end if;
  -- No máximo 3 pedidos por hora por conta.
  if (select count(*) from private.eva_phone_change_requests x
       where x.user_id = p_user and x.created_at > now() - interval '1 hour') >= 3 then
    return jsonb_build_object('state','rate_limited'); end if;
  update private.eva_phone_change_requests set status = 'CANCELED' where user_id = p_user and status = 'REQUESTED';
  select a.empresa_id into v_empresa from private.eva_patient_auth_accounts a where a.user_id = p_user;
  select case when coalesce(i.eva_role, 'client') = 'client' then 'PATIENT' else 'EVA_USER' end into v_kind
    from public.eva_identity_profiles i where i.user_id = p_user;
  insert into private.eva_phone_change_requests(token_hash,user_id,empresa_id,subject_kind,channel,chat_session_id,device_hash,
      old_phone,new_phone,old_otp_hash,new_otp_hash,pin_checked,requested_by,ip_hash)
    values(p_token_hash,p_user,v_empresa,coalesce(v_kind,'PATIENT'),p_channel,p_chat_session,p_device_hash,
      v_old,v_new,p_old_otp_hash,p_new_otp_hash,coalesce(p_pin_checked,false),p_user,p_ip_hash)
    returning * into r;
  insert into private.eva_phone_change_deliveries(request_id,target)
    select r.id, t from unnest(case when p_channel = 'PORTAL' then array['CODE_OLD','CODE_NEW'] else array['CODE_NEW'] end) t;
  return jsonb_build_object('state','requested','requestId',r.id,'oldHint',right(v_old,4),'newHint',right(v_new,4),
    'newPhone','+'||v_new);
end $$;
revoke all on function private.eva_phone_change_open(uuid,text,text,text,text,text,boolean,uuid,text,text) from public,anon,authenticated,service_role;

-- Conclui um pedido já conferido: Auth e perfil no número novo, marcas apagadas, outros
-- aparelhos fora, avisos aos dois números na fila, registro e evento (sem número).
-- SECURITY DEFINER (justificativa): grava auth.users, perfil e tabelas private; sem EXECUTE
-- para a API, só as RPCs service_role abaixo chamam, depois de conferir os códigos.
create function private.eva_phone_change_apply(p_request uuid, p_keep_device text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r private.eva_phone_change_requests;
begin
  select * into r from private.eva_phone_change_requests where id = p_request for update;
  if r.id is null or r.status <> 'REQUESTED' or r.expires_at <= now() then return jsonb_build_object('state','expired'); end if;
  -- Outra conta pode ter pegado o número enquanto o código ia e voltava.
  if private.eva_phone_change_in_use(r.user_id, r.new_phone) then
    update private.eva_phone_change_requests set status = 'CANCELED' where id = r.id;
    return jsonb_build_object('state','phone_in_use');
  end if;
  -- O número antigo tem de continuar sendo o seguro (nada mudou no meio do caminho).
  if private.eva_phone_safe(r.user_id) is distinct from r.old_phone then
    update private.eva_phone_change_requests set status = 'CANCELED' where id = r.id;
    return jsonb_build_object('state','expired');
  end if;
  update auth.users set phone = r.new_phone, phone_confirmed_at = now(), updated_at = now() where id = r.user_id;
  update public.eva_identity_profiles set phone = r.new_phone, updated_at = now() where user_id = r.user_id;
  delete from private.eva_phone_unverified where user_id = r.user_id;
  -- Nenhuma conversa do usuário (nem a do número antigo) segue autorizada pelo PIN ou código.
  update private.eva_whatsapp_chat_sessions set pin_verified_until = null, otp_verified_at = null, updated_at = now()
   where user_id = r.user_id;
  update private.eva_patient_auth_devices set revoked_at = now(), ciphertext = null, pin_hash = null,
      unlocked_until = now(), version = version + 1
   where user_id = r.user_id and revoked_at is null and token_hash is distinct from p_keep_device;
  update private.eva_phone_change_requests set status = 'COMPLETED', completed_at = clock_timestamp() where id = r.id;
  insert into private.eva_phone_change_deliveries(request_id,target) values (r.id,'NOTICE_OLD'),(r.id,'NOTICE_NEW')
    on conflict do nothing;
  if r.empresa_id is not null then
    perform private.eva_patient_auth_record(r.user_id, r.empresa_id, 'phone_changed', r.id, 1);
  end if;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  select e, 'identity.phone', r.user_id, 'identity.phone.changed', 'USER_REQUEST',
    jsonb_build_object('requestId',r.id,'channel',r.channel,'subjectKind',r.subject_kind,'pinChecked',r.pin_checked,
      'doubleOtp',r.channel = 'PORTAL','externalEffects',false), r.user_id
    from (select coalesce(r.empresa_id, (select m.empresa_id from public.crm_empresa_members m
            where m.user_id = r.user_id and m.active order by m.created_at, m.empresa_id limit 1)) e) x
   where e is not null;
  return jsonb_build_object('state','completed','requestId',r.id,'oldHint',right(r.old_phone,4),'newHint',right(r.new_phone,4),
    'oldPhone','+'||r.old_phone,'newPhone','+'||r.new_phone);
end $$;
revoke all on function private.eva_phone_change_apply(uuid,text) from public,anon,authenticated,service_role;

-- ── Número digitado por outra pessoa ───────────────────────────────────────────────────────
-- Quem grava o telefone de OUTRA conta (admin, C-level no benefício de colaborador) deixa o
-- número marcado como não provado. O próprio dono (JWT dele) e o servidor (service_role, nos
-- fluxos de código) não marcam. Nunca bloqueia a gravação.
-- SECURITY DEFINER (justificativa): grava a marca em private a partir de um gatilho de tabela
-- public; não tem EXECUTE para ninguém (só o gatilho).
create function private.eva_phone_unverified_mark()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_phone text := nullif(private.eva_whatsapp_chat_phone(new.phone), '');
begin
  if tg_op = 'UPDATE' then
    if old.phone is not distinct from new.phone then return new; end if;
  end if;
  if v_phone is not null and auth.uid() is not null and auth.uid() is distinct from new.user_id then
    insert into private.eva_phone_unverified(user_id, phone, set_by, source)
      values (new.user_id, v_phone, auth.uid(), 'ADMIN_EDIT')
      on conflict (user_id, phone) do nothing;
  end if;
  return new;
exception when others then
  return new;
end $$;
revoke all on function private.eva_phone_unverified_mark() from public,anon,authenticated,service_role;
create trigger eva_phone_unverified_mark
  after insert or update of phone on public.eva_identity_profiles
  for each row execute function private.eva_phone_unverified_mark();

-- Os números que o benefício de colaborador já gravou (phoneSet) e o dono nunca confirmou.
insert into private.eva_phone_unverified(user_id, phone, set_by, source)
select distinct i.user_id, private.eva_whatsapp_chat_phone(i.phone), c.actor_user_id, 'COLLABORATOR_BENEFIT'
  from public.eva_commands c
  join public.eva_identity_profiles i on i.user_id = c.aggregate_id
 where c.command_type = 'patient.collaborator_benefit.change'
   and c.payload->>'action' = 'grant' and c.payload->>'phoneSet' = 'true'
   and nullif(i.phone, '') is not null
   and private.eva_whatsapp_chat_phone(i.phone) ~ '^[0-9]{10,15}$'
   and not exists(select 1 from auth.users u where u.id = i.user_id and u.phone_confirmed_at is not null
     and private.eva_whatsapp_chat_phone(u.phone) = private.eva_whatsapp_chat_phone(i.phone))
on conflict (user_id, phone) do nothing;

-- ── Para a faixa transacional da F7 ─────────────────────────────────────────────────────────
-- O destino é de uma troca de número em curso: o número novo de um pedido aberto, ou um dos
-- dois números de uma troca concluída há no máximo 10 minutos (o aviso). Só leitura.
-- SECURITY DEFINER (justificativa): lê a tabela private de pedidos; sem EXECUTE para a API, só o
-- gate da F7 (DEFINER) chama.
create function private.eva_phone_change_destination_pending(p_destination text)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from private.eva_phone_change_requests r
     where (r.status = 'REQUESTED' and r.expires_at > now()
             and r.new_phone = private.eva_whatsapp_chat_phone(p_destination))
        or (r.status = 'COMPLETED' and r.completed_at > now() - interval '10 minutes'
             and private.eva_whatsapp_chat_phone(p_destination) in (r.old_phone, r.new_phone)));
$$;
revoke all on function private.eva_phone_change_destination_pending(text) from public,anon,authenticated,service_role;

-- Aviso que não saiu: um evento de alerta por pedido e destino (sem número), para a
-- operação (Saúde do sistema / F14) avisar ou chamar a pessoa.
-- SECURITY DEFINER (justificativa): grava no eva_event_ledger a partir das RPCs service_role;
-- sem EXECUTE para a API.
create function private.eva_phone_change_notice_failed(p_request uuid, p_target text)
returns void language plpgsql security definer set search_path = '' as $$
declare r private.eva_phone_change_requests; v_empresa uuid;
begin
  select * into r from private.eva_phone_change_requests where id = p_request;
  if r.id is null then return; end if;
  v_empresa := coalesce(r.empresa_id, (select m.empresa_id from public.crm_empresa_members m
    where m.user_id = r.user_id and m.active order by m.created_at, m.empresa_id limit 1));
  if v_empresa is null or exists(select 1 from public.eva_event_ledger e where e.empresa_id = v_empresa
      and e.event_type = 'identity.phone.change_notice_failed' and e.aggregate_id = r.user_id
      and e.payload->>'requestId' = r.id::text and e.payload->>'target' = p_target) then return; end if;
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values (v_empresa, 'identity.phone', r.user_id, 'identity.phone.change_notice_failed',
    jsonb_build_object('requestId', r.id, 'target', p_target, 'channel', r.channel, 'severity', 'high',
      'action', 'contact_old_number', 'externalEffects', false), r.user_id);
end $$;
revoke all on function private.eva_phone_change_notice_failed(uuid,text) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): o chat avisa que o aviso ao número novo não saiu; só
-- service_role executa e a primeira linha exige service_role; search_path vazio.
create function public.eva_phone_change_chat_notice_failed(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_id uuid;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id;
  if s.id is null then return jsonb_build_object('recorded', false); end if;
  select r.id into v_id from private.eva_phone_change_requests r
   where r.chat_session_id = s.id and r.status = 'COMPLETED' and r.completed_at > now() - interval '1 hour'
   order by r.completed_at desc limit 1;
  if v_id is null then return jsonb_build_object('recorded', false); end if;
  update private.eva_phone_change_deliveries set status = 'FAILED', finished_at = now()
   where request_id = v_id and target = 'NOTICE_NEW' and status in ('PENDING','SENDING');
  perform private.eva_phone_change_notice_failed(v_id, 'NOTICE_NEW');
  return jsonb_build_object('recorded', true);
end $$;
revoke all on function public.eva_phone_change_chat_notice_failed(uuid) from public,anon,authenticated;
grant execute on function public.eva_phone_change_chat_notice_failed(uuid) to service_role;

-- (2) Código de login pelo chat: o destino é sempre o número seguro (Auth confirmado, senão o
-- perfil que ninguém mais digitou), com a flag de troca ligada ou não. Número digitado por
-- admin nunca recebe o código da conta.
-- SECURITY DEFINER (justificativa): grava o código (hash) na sessão private e lê o telefone cadastrado; só service_role executa e a primeira linha exige service_role; search_path vazio, sem EXECUTE para anon/authenticated.
create or replace function public.eva_whatsapp_chat_otp_issue(p_conversation_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_code text; v_holder boolean; v_destination text;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or s.user_id is null or not private.eva_whatsapp_chat_enabled(s.empresa_id) then
    return jsonb_build_object('outcome', 'UNAVAILABLE');
  end if;
  v_destination := private.eva_phone_safe(s.user_id);
  v_holder := v_destination = s.contact_phone;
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

-- ── Canal WhatsApp (a conversa do número seguro) ────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): lê a sessão private do chat e abre o pedido; só service_role
-- executa e a primeira linha exige service_role; search_path vazio.
create function public.eva_phone_change_chat_start(p_conversation_id uuid, p_new_phone text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; v_pin boolean; v_code text; v_token text; v jsonb; v_hash text;
  v_empresa uuid;
begin
  perform private.eva_whatsapp_chat_require_service();
  -- Flag desligada na empresa da conversa: o chat segue exatamente como hoje (sem sessão nova).
  select c.empresa_id into v_empresa from public.conversations c where c.id = p_conversation_id;
  if v_empresa is null or not private.eva_whatsapp_chat_enabled(v_empresa)
    or not private.eva_patient_plan_flag(v_empresa, 'eva.troca_numero_otp_duplo') then
    return jsonb_build_object('outcome','DISABLED'); end if;
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE' for update;
  if s.id is null or s.user_id is null then return jsonb_build_object('outcome','NO_SESSION'); end if;
  if not private.eva_phone_change_enabled(s.user_id) then return jsonb_build_object('outcome','DISABLED'); end if;
  -- Só a conversa do número seguro troca o número (de outro número: portal ou atendente).
  if private.eva_phone_safe(s.user_id) is distinct from s.contact_phone then
    return jsonb_build_object('outcome','NOT_SAFE_PHONE'); end if;
  v_pin := exists(select 1 from private.eva_patient_auth_accounts a where a.user_id = s.user_id and a.pin_hash is not null);
  if v_pin and not coalesce(s.pin_verified_until > now(), false) then
    return jsonb_build_object('outcome','PIN_REQUIRED'); end if;
  -- O código é gerado aqui e só o seu hash fica no pedido (sha256(token:código)); o token
  -- nunca sai do banco: a conversa confere pelo pedido aberto da própria sessão.
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  v_code := lpad(((('x' || encode(extensions.gen_random_bytes(4), 'hex'))::bit(32)::bigint) % 1000000)::text, 6, '0');
  v_hash := encode(extensions.digest(v_token || ':' || v_code, 'sha256'), 'hex');
  v := private.eva_phone_change_open(s.user_id, 'WHATSAPP', encode(extensions.digest(v_token, 'sha256'), 'hex'),
    p_new_phone, null, v_hash, v_pin, s.id, null, null);
  if v->>'state' <> 'requested' then
    return jsonb_build_object('outcome', upper(v->>'state')); end if;
  update private.eva_phone_change_requests set chat_token = v_token where id = (v->>'requestId')::uuid;
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.phone_change.requested');
  return jsonb_build_object('outcome','ISSUED','code',v_code,
    'destination',v->>'newPhone','destinationHint',v->>'newHint');
end $$;
revoke all on function public.eva_phone_change_chat_start(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_phone_change_chat_start(uuid,text) to service_role;

-- SECURITY DEFINER (justificativa): confere o código do número novo e conclui pela função do
-- núcleo; só service_role executa e a primeira linha exige service_role; search_path vazio.
create function public.eva_phone_change_chat_verify(p_conversation_id uuid, p_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare s private.eva_whatsapp_chat_sessions; r private.eva_phone_change_requests; v jsonb;
begin
  perform private.eva_whatsapp_chat_require_service();
  select * into s from private.eva_whatsapp_chat_sessions where conversation_id = p_conversation_id and status = 'ACTIVE';
  if s.id is null or s.user_id is null then return jsonb_build_object('outcome','EXPIRED'); end if;
  select * into r from private.eva_phone_change_requests
   where chat_session_id = s.id and user_id = s.user_id and channel = 'WHATSAPP' and status = 'REQUESTED' for update;
  if r.id is null or r.expires_at <= now() or r.chat_token is null then
    return jsonb_build_object('outcome','EXPIRED'); end if;
  if r.attempts >= 5 then return jsonb_build_object('outcome','LOCKED'); end if;
  if coalesce(p_code,'') !~ '^[0-9]{6}$'
    or encode(extensions.digest(r.chat_token || ':' || p_code, 'sha256'), 'hex') <> r.new_otp_hash then
    update private.eva_phone_change_requests set attempts = attempts + 1,
        status = case when attempts + 1 >= 5 then 'LOCKED' else status end
     where id = r.id returning * into r;
    return jsonb_build_object('outcome', case when r.attempts >= 5 then 'LOCKED' else 'WRONG' end);
  end if;
  v := private.eva_phone_change_apply(r.id, null);
  if v->>'state' <> 'completed' then return jsonb_build_object('outcome', upper(v->>'state')); end if;
  update private.eva_phone_change_deliveries set status = 'SENT', finished_at = now()
   where request_id = r.id and target = 'CODE_NEW' and status = 'PENDING';
  perform private.eva_whatsapp_chat_event(s, 'whatsapp.chat.phone_change.completed');
  return jsonb_build_object('outcome','OK','oldHint',v->>'oldHint','newHint',v->>'newHint','destination',v->>'newPhone');
end $$;
revoke all on function public.eva_phone_change_chat_verify(uuid,text) from public,anon,authenticated;
grant execute on function public.eva_phone_change_chat_verify(uuid,text) to service_role;

-- ── Canal portal (BFF do paciente) ─────────────────────────────────────────────────────────
alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_phone_change;
revoke all on function private.eva_patient_auth_command_pre_phone_change(text,jsonb) from public,anon,authenticated,service_role;

-- SECURITY DEFINER (justificativa): substitui o comando do BFF do paciente, que já é SECURITY
-- DEFINER e lê/grava as tabelas private do login; search_path vazio, só service_role tem EXECUTE
-- e a primeira linha recusa qualquer JWT que não seja service_role. Ações novas:
--   phone_change_request  (aparelho destravado pelo PIN; dois códigos, HMAC do BFF)
--   phone_change_verify   (os dois códigos certos; conclui)
--   phone_change_claim / phone_change_finish (Edge eva-patient-auth-send-code: código ou aviso)
create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash';
  d private.eva_patient_auth_devices%rowtype;
  r private.eva_phone_change_requests%rowtype;
  x private.eva_phone_change_deliveries%rowtype;
  v jsonb; v_route record; v_outbox uuid; v_target text:=upper(coalesce(p_payload->>'target',''));
begin
  if coalesce(auth.jwt()->>'role','') is distinct from 'service_role' then
    raise exception 'patient_auth_denied' using errcode='42501';
  end if;
  if p_action not in ('phone_change_status','phone_change_request','phone_change_verify','phone_change_claim','phone_change_finish') then
    return private.eva_patient_auth_command_pre_phone_change(p_action,p_payload);
  end if;
  -- O portal só mostra "Trocar número" com a flag ligada e um número seguro na conta.
  if p_action='phone_change_status' then
    select * into d from private.eva_patient_auth_devices where token_hash=p_payload->>'device_hash';
    if not found or d.revoked_at is not null or d.expires_at<=now() then return jsonb_build_object('enabled',false); end if;
    return jsonb_build_object('enabled',private.eva_phone_change_enabled(d.user_id) and private.eva_phone_safe(d.user_id) is not null,
      'phoneHint',right(coalesce(private.eva_phone_safe(d.user_id),''),4));
  end if;
  if coalesce(v_hash,'') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;

  if p_action in ('phone_change_request','phone_change_verify') then
    select * into d from private.eva_patient_auth_devices where token_hash=p_payload->>'device_hash';
    -- Logado com o número válido E destravado pelo PIN neste aparelho agora.
    if not found or d.revoked_at is not null or d.expires_at<=now() or d.unlocked_until<=now() then
      return jsonb_build_object('state','authentication_required'); end if;
    if p_action='phone_change_request' then
      if coalesce(p_payload->>'otp_hmac_old','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'otp_hmac_new','') !~ '^[0-9a-f]{64}$'
        or p_payload->>'otp_hmac_old' = p_payload->>'otp_hmac_new' then
        return jsonb_build_object('state','invalid_request'); end if;
      return private.eva_phone_change_open(d.user_id,'PORTAL',v_hash,p_payload->>'new_phone',
        p_payload->>'otp_hmac_old',p_payload->>'otp_hmac_new',true,null,d.token_hash,
        case when coalesce(p_payload->>'ip_hash','') ~ '^[0-9a-f]{64}$' then p_payload->>'ip_hash' end);
    end if;
    select * into r from private.eva_phone_change_requests where token_hash=v_hash for update;
    if not found or r.channel<>'PORTAL' or r.user_id<>d.user_id or r.device_hash is distinct from d.token_hash
      or r.status<>'REQUESTED' or r.expires_at<=now() then return jsonb_build_object('state','expired'); end if;
    if r.attempts>=5 then return jsonb_build_object('state','locked'); end if;
    if p_payload->>'otp_hmac_old' is distinct from r.old_otp_hash or p_payload->>'otp_hmac_new' is distinct from r.new_otp_hash then
      update private.eva_phone_change_requests set attempts=attempts+1,
          status=case when attempts+1>=5 then 'LOCKED' else status end
       where id=r.id returning * into r;
      return jsonb_build_object('state',case when r.attempts>=5 then 'locked' else 'wrong_code' end,'remaining',5-r.attempts);
    end if;
    v:=private.eva_phone_change_apply(r.id,d.token_hash);
    return jsonb_build_object('state',v->>'state','newHint',v->>'newHint');
  end if;

  -- Envio pela Edge (código ao antigo/novo ou aviso aos dois). O banco escolhe o destino.
  if v_target not in ('CODE_OLD','CODE_NEW','NOTICE_OLD','NOTICE_NEW') then return '{}'::jsonb; end if;
  select * into r from private.eva_phone_change_requests where token_hash=v_hash;
  if not found then return '{}'::jsonb; end if;
  select * into x from private.eva_phone_change_deliveries where request_id=r.id and target=v_target for update;
  if not found then return '{}'::jsonb; end if;
  if p_action='phone_change_claim' then
    if x.status<>'PENDING' or (v_target like 'CODE%' and (r.status<>'REQUESTED' or r.expires_at<=now()))
      or (v_target like 'NOTICE%' and (r.status<>'COMPLETED' or r.completed_at<=now()-interval '1 hour')) then
      return '{}'::jsonb; end if;
    select rt.* into v_route from private.eva_patient_self_registration_active_route() rt
      join public.eva_clinic_product_config cfg on cfg.empresa_id=rt.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where rt.empresa_id=r.empresa_id and cfg.metadata->>'patientRegistrationDeviceId'=rt.device_id::text
        and cfg.metadata->>'patientRegistrationAgentId'=rt.agent_id::text;
    if v_route.device_id is null then
      update private.eva_phone_change_deliveries set status='FAILED',finished_at=now() where request_id=r.id and target=v_target;
      return '{}'::jsonb;
    end if;
    insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
      values(null,v_route.device_id,
        case when v_target like 'CODE%' then 'clinic_first_access_otp' else 'patient_auth_security_notice' end,
        'patient-phone-change:'||lower(v_target)||':'||r.id,
        case when v_target like 'CODE%' then 'Código para trocar o número no Portal MobiMedical'
             else 'Aviso de troca de número no Portal MobiMedical' end,
        'sending',1,now()) returning id into v_outbox;
    update private.eva_phone_change_deliveries set status='SENDING',outbox_id=v_outbox where request_id=r.id and target=v_target;
    return jsonb_build_object('phone','+'||case when v_target in ('CODE_OLD','NOTICE_OLD') then r.old_phone else r.new_phone end,
      'device_id',v_route.device_id,'instance_name',v_route.instance_name,'api_url',v_route.api_url,'outbox_id',v_outbox,
      'target',v_target,'new_hint',right(r.new_phone,4),'completed_at',r.completed_at);
  end if;
  if x.status<>'SENDING' then return '{}'::jsonb; end if;
  update public.message_delivery_outbox set status=case when p_payload->>'confirmed'='true' then 'sent' else 'delivery_unknown' end,
    provider_message_id=case when p_payload->>'confirmed'='true' then left(p_payload->>'message_id',200) end,
    sent_at=case when p_payload->>'confirmed'='true' then now() end,updated_at=now()
    where id=x.outbox_id and status='sending';
  update private.eva_phone_change_deliveries set status=case when p_payload->>'confirmed'='true' then 'SENT' else 'FAILED' end,
      finished_at=now() where request_id=r.id and target=v_target;
  -- Aviso da troca que não saiu: alerta visível (evento), não só log. O número antigo precisa saber.
  if v_target like 'NOTICE%' and p_payload->>'confirmed' is distinct from 'true' then
    perform private.eva_phone_change_notice_failed(r.id, v_target);
  end if;
  return jsonb_build_object('completed',true);
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;
