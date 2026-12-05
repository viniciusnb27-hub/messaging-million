begin;

-- BFF do app MobiMedical (/api/patient-mobile, flag eva.patient_mobile_auth = env
-- EVA_PATIENT_MOBILE_AUTH_ENABLED, nasce desligada). O app guarda só dois tokens opacos;
-- aqui ficam apenas os HMAC deles, o aparelho (HMAC do device_id) e o "pote" cifrado
-- (AES-256-GCM no servidor) com os mesmos valores que o portal web guarda em cookies
-- __Host-. O JWT do Supabase continua selado em eva_patient_auth_command, como no web.
-- dono: Ederson (liga e desliga pela env EVA_PATIENT_MOBILE_AUTH_ENABLED no servidor)
create table private.eva_patient_mobile_sessions (
  id uuid primary key default gen_random_uuid(),
  device_hash text not null check (device_hash ~ '^[0-9a-f]{64}$'),
  -- flow: login ou cadastro em andamento; pending_verification: conta do app criada,
  -- celular ainda não confirmado pelo código; active: sessão do paciente aberta.
  state text not null check (state in ('flow', 'pending_verification', 'active')),
  user_id uuid references auth.users(id) on delete cascade,
  jar text not null check (length(jar) between 1 and 16384),
  jar_version integer not null default 1,
  access_hash text not null unique check (access_hash ~ '^[0-9a-f]{64}$'),
  access_expires_at timestamptz not null,
  refresh_hash text not null unique check (refresh_hash ~ '^[0-9a-f]{64}$'),
  refresh_expires_at timestamptz not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  revoked_at timestamptz,
  revoked_reason text check (revoked_reason is null or revoked_reason ~ '^[a-z_]{3,40}$')
);
create index eva_patient_mobile_sessions_user_idx
  on private.eva_patient_mobile_sessions(user_id) where revoked_at is null;
create index eva_patient_mobile_sessions_expiry_idx
  on private.eva_patient_mobile_sessions(refresh_expires_at);
alter table private.eva_patient_mobile_sessions enable row level security;
revoke all on private.eva_patient_mobile_sessions from public, anon, authenticated, service_role;

-- Refresh tokens já trocados: apresentar um deles de novo é reuso (token roubado ou cópia)
-- e derruba a sessão inteira.
create table private.eva_patient_mobile_refresh_used (
  refresh_hash text primary key check (refresh_hash ~ '^[0-9a-f]{64}$'),
  session_id uuid not null references private.eva_patient_mobile_sessions(id) on delete cascade,
  used_at timestamptz not null default now()
);
create index eva_patient_mobile_refresh_used_session_idx
  on private.eva_patient_mobile_refresh_used(session_id);
alter table private.eva_patient_mobile_refresh_used enable row level security;
revoke all on private.eva_patient_mobile_refresh_used from public, anon, authenticated, service_role;

-- Teto de tentativas por CPF, por aparelho e por IP (só HMAC, nunca o valor).
create table private.eva_patient_mobile_rate_events (
  id bigint generated always as identity primary key,
  bucket_hash text not null check (bucket_hash ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now()
);
create index eva_patient_mobile_rate_events_bucket_idx
  on private.eva_patient_mobile_rate_events(bucket_hash, created_at);
-- A limpeza aos poucos em 'create' anda por data, sem balde.
create index eva_patient_mobile_rate_events_created_idx
  on private.eva_patient_mobile_rate_events(created_at);
alter table private.eva_patient_mobile_rate_events enable row level security;
revoke all on private.eva_patient_mobile_rate_events from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): as três tabelas são privadas e sem grant a ninguém;
-- só esta função, chamada pelo BFF com service_role, lê e grava nelas. Troca de refresh,
-- detecção de reuso e revogação precisam ser atômicas (for update) no banco.
-- Desvincula o aparelho do push depois de uma revogação sem JWT (troca de PIN com revoke_user,
-- replay de refresh, sessão pendente). A tabela private.eva_patient_push_devices vem da migration
-- 20261106110000, criada antes desta. Só fica se o dono da linha tem sessão ativa e dentro do
-- prazo nesse aparelho: sessão vencida, de cadastro ou de outra conta não segura o push.
-- Falha aqui nunca pode impedir a revogação: o erro é engolido.
create function private.eva_patient_mobile_unlink_push(p_device_hashes text[])
returns void
language plpgsql
security definer
set search_path = ''
as $f$
begin
  if p_device_hashes is null then return; end if;
  delete from private.eva_patient_push_devices d
  where d.device_hash = any(p_device_hashes)
    and not exists (
      select 1 from private.eva_patient_mobile_sessions s
      where s.device_hash = d.device_hash and s.user_id = d.user_id and s.state = 'active'
        and s.revoked_at is null and s.refresh_expires_at > now());
exception when others then
  null;
end;
$f$;
revoke all on function private.eva_patient_mobile_unlink_push(text[])
  from public, anon, authenticated, service_role;

-- Outra conta entrou neste aparelho: o push da conta anterior não pode chegar para ela.
-- Mesma regra da função acima: falha aqui nunca impede a sessão.
create function private.eva_patient_mobile_claim_push(p_device_hash text, p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $f$
begin
  if p_user_id is null then return; end if;
  delete from private.eva_patient_push_devices d
  where d.device_hash = p_device_hash and d.user_id <> p_user_id;
exception when others then
  null;
end;
$f$;
revoke all on function private.eva_patient_mobile_claim_push(text, uuid)
  from public, anon, authenticated, service_role;

create function public.eva_patient_mobile_session_command(p_action text, p_payload jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row private.eva_patient_mobile_sessions%rowtype;
  v_used private.eva_patient_mobile_refresh_used%rowtype;
  v_count integer;
  v_found boolean;
  v_hashes text[];
  v_user uuid;
  v_challenge uuid;
  v_hex constant text := '^[0-9a-f]{64}$';
begin
  if coalesce(auth.jwt()->>'role', '') is distinct from 'service_role' then
    raise exception 'patient_mobile_denied' using errcode = '42501';
  end if;
  if p_payload is null or jsonb_typeof(p_payload) is distinct from 'object' then
    raise exception 'patient_mobile_invalid' using errcode = '22023';
  end if;

  if p_action = 'create' then
    if coalesce(p_payload->>'state', '') not in ('flow', 'pending_verification', 'active') then
      raise exception 'patient_mobile_invalid' using errcode = '22023';
    end if;
    insert into private.eva_patient_mobile_sessions(
      device_hash, state, user_id, jar, access_hash, access_expires_at,
      refresh_hash, refresh_expires_at
    ) values (
      p_payload->>'device_hash',
      p_payload->>'state',
      nullif(p_payload->>'user_id', '')::uuid,
      p_payload->>'jar',
      p_payload->>'access_hash',
      now() + make_interval(secs => (p_payload->>'access_ttl')::integer),
      p_payload->>'refresh_hash',
      now() + make_interval(secs => (p_payload->>'refresh_ttl')::integer)
    ) returning * into v_row;
    perform private.eva_patient_mobile_claim_push(v_row.device_hash, v_row.user_id);
    -- Limpeza aos poucos, sem agendador: sessões vencidas ou revogadas há mais de 1 dia
    -- (inclui cadastro pendente não confirmado no prazo) e tentativas com mais de 1 dia.
    delete from private.eva_patient_mobile_sessions
      where id in (select s.id from private.eva_patient_mobile_sessions s
        where s.refresh_expires_at < now() - interval '1 day'
           or s.revoked_at < now() - interval '1 day'
        order by s.refresh_expires_at limit 100);
    delete from private.eva_patient_mobile_rate_events
      where id in (select r.id from private.eva_patient_mobile_rate_events r
        where r.created_at < now() - interval '1 day' order by r.created_at limit 200);
    return jsonb_build_object('session_id', v_row.id);
  end if;

  if p_action = 'authenticate' then
    select * into v_row from private.eva_patient_mobile_sessions s
      where s.access_hash = p_payload->>'access_hash';
    if not found or v_row.revoked_at is not null
      or v_row.device_hash is distinct from p_payload->>'device_hash' then
      return jsonb_build_object('state', 'invalid');
    end if;
    -- allow_expired: só o logout, que encerra a sessão mesmo com o token de acesso vencido.
    if (v_row.access_expires_at <= now() or v_row.refresh_expires_at <= now())
      and coalesce((p_payload->>'allow_expired')::boolean, false) is not true then
      return jsonb_build_object('state', 'expired');
    end if;
    return jsonb_build_object(
      'state', 'valid', 'session_id', v_row.id, 'session_state', v_row.state,
      'user_id', v_row.user_id, 'jar', v_row.jar, 'jar_version', v_row.jar_version
    );
  end if;

  if p_action = 'save' then
    update private.eva_patient_mobile_sessions s set
      jar = p_payload->>'jar',
      jar_version = s.jar_version + 1,
      state = coalesce(p_payload->>'state', s.state),
      user_id = coalesce(nullif(p_payload->>'user_id', '')::uuid, s.user_id),
      refresh_expires_at = case when p_payload ? 'refresh_ttl'
        then now() + make_interval(secs => (p_payload->>'refresh_ttl')::integer)
        else s.refresh_expires_at end,
      updated_at = now()
    where s.id = (p_payload->>'session_id')::uuid
      and s.jar_version = (p_payload->>'jar_version')::integer
      and s.revoked_at is null
    returning * into v_row;
    if not found then return jsonb_build_object('saved', false); end if;
    if nullif(p_payload->>'user_id', '') is not null then
      perform private.eva_patient_mobile_claim_push(v_row.device_hash, v_row.user_id);
    end if;
    return jsonb_build_object('saved', true, 'jar_version', v_row.jar_version);
  end if;

  if p_action = 'rotate' then
    -- Novo par de tokens para a mesma sessão (troca de PIN, conta confirmada).
    select * into v_row from private.eva_patient_mobile_sessions s
      where s.id = (p_payload->>'session_id')::uuid for update;
    if not found or v_row.revoked_at is not null then
      return jsonb_build_object('rotated', false);
    end if;
    insert into private.eva_patient_mobile_refresh_used(refresh_hash, session_id)
      values (v_row.refresh_hash, v_row.id) on conflict do nothing;
    update private.eva_patient_mobile_sessions s set
      access_hash = p_payload->>'access_hash',
      access_expires_at = now() + make_interval(secs => (p_payload->>'access_ttl')::integer),
      refresh_hash = p_payload->>'refresh_hash',
      refresh_expires_at = now() + make_interval(secs => (p_payload->>'refresh_ttl')::integer),
      updated_at = now()
    where s.id = v_row.id;
    return jsonb_build_object('rotated', true);
  end if;

  if p_action = 'refresh' then
    if coalesce(p_payload->>'refresh_hash', '') !~ v_hex then
      return jsonb_build_object('state', 'invalid');
    end if;
    select * into v_used from private.eva_patient_mobile_refresh_used u
      where u.refresh_hash = p_payload->>'refresh_hash';
    if found then
      -- Reuso: revoga a sessão e devolve o pote uma única vez, para o BFF encerrar a sessão
      -- nativa. A linha fica sem ele: cadastro pendente guarda CPF e PIN ali.
      select * into v_row from private.eva_patient_mobile_sessions s
        where s.id = v_used.session_id for update;
      update private.eva_patient_mobile_sessions s set
        jar = 'revoked',
        revoked_at = coalesce(s.revoked_at, now()),
        revoked_reason = coalesce(s.revoked_reason, 'refresh_reuse'), updated_at = now()
      where s.id = v_used.session_id;
      if v_row.id is not null then
        perform private.eva_patient_mobile_unlink_push(array[v_row.device_hash]);
      end if;
      -- O reuso pode vir de outro aparelho: o pote só abre com o aparelho da própria sessão.
      return jsonb_build_object('state', 'reused', 'session_id', v_used.session_id,
        'jar', v_row.jar, 'device_hash', v_row.device_hash);
    end if;
    select * into v_row from private.eva_patient_mobile_sessions s
      where s.refresh_hash = p_payload->>'refresh_hash' for update;
    if not found or v_row.revoked_at is not null or v_row.refresh_expires_at <= now()
      or v_row.device_hash is distinct from p_payload->>'device_hash' then
      return jsonb_build_object('state', 'invalid');
    end if;
    insert into private.eva_patient_mobile_refresh_used(refresh_hash, session_id)
      values (v_row.refresh_hash, v_row.id);
    update private.eva_patient_mobile_sessions s set
      access_hash = p_payload->>'access_hash',
      access_expires_at = now() + make_interval(secs => (p_payload->>'access_ttl')::integer),
      refresh_hash = p_payload->>'new_refresh_hash',
      refresh_expires_at = case when v_row.state = 'active'
        then now() + make_interval(secs => (p_payload->>'refresh_ttl')::integer)
        else v_row.refresh_expires_at end,
      updated_at = now()
    where s.id = v_row.id returning * into v_row;
    return jsonb_build_object('state', 'rotated', 'session_id', v_row.id,
      'session_state', v_row.state, 'refresh_expires_at', v_row.refresh_expires_at);
  end if;

  if p_action = 'revoke' then
    -- O pote sai junto: num cadastro pendente ele guarda nome, CPF, celular e PIN, e o app
    -- já ouviu "deleted". Sessão revogada nunca mais abre o pote.
    update private.eva_patient_mobile_sessions s set
      jar = 'revoked',
      revoked_at = coalesce(s.revoked_at, now()),
      revoked_reason = coalesce(s.revoked_reason, p_payload->>'reason'), updated_at = now()
    where s.id = (p_payload->>'session_id')::uuid returning * into v_row;
    v_found := found;
    if v_found then
      perform private.eva_patient_mobile_unlink_push(array[v_row.device_hash]);
    end if;
    return jsonb_build_object('revoked', v_found);
  end if;

  if p_action = 'revoke_user' then
    with u as (
      update private.eva_patient_mobile_sessions s set
        jar = 'revoked',
        revoked_at = now(), revoked_reason = p_payload->>'reason', updated_at = now()
      where s.user_id = (p_payload->>'user_id')::uuid
        and s.revoked_at is null
        and s.id is distinct from nullif(p_payload->>'except_session_id', '')::uuid
      returning s.device_hash)
    select count(*), array_agg(distinct u.device_hash) into v_count, v_hashes from u;
    perform private.eva_patient_mobile_unlink_push(v_hashes);
    return jsonb_build_object('revoked', v_count);
  end if;

  if p_action = 'discard_registration' then
    -- Exclusão pedida num cadastro ainda pendente. eva-patient-self-registration-start já criou
    -- um usuário provisório e a reserva com nome e celular; os dois saem aqui. Só se ele ainda é
    -- provisório (mesmas condições de registration_reserve e celular sem confirmar): conta real
    -- nunca é apagada por esta ação.
    if coalesce(p_payload->>'token_hash', '') !~ v_hex then
      raise exception 'patient_mobile_invalid' using errcode = '22023';
    end if;
    perform pg_advisory_xact_lock(hashtextextended('patient-auth:global', 0));
    select n.challenge_id, n.user_id into v_challenge, v_user
      from private.eva_patient_registration_native n
      where n.token_hash = p_payload->>'token_hash' for update;
    -- Sem reserva: o CPF já tinha conta e a resposta do cadastro foi neutra. Nada foi criado.
    if v_challenge is null then return jsonb_build_object('discarded', true); end if;
    if v_user is not null and (
      not exists(select 1 from auth.users u where u.id = v_user and u.phone_confirmed_at is null
        and u.raw_app_meta_data->>'eva_patient_native_registration' = 'true')
      or exists(select 1 from public.profiles p where p.id = v_user)
      or exists(select 1 from public.user_roles r where r.user_id = v_user)
      or exists(select 1 from public.crm_empresa_members m where m.user_id = v_user)
      or exists(select 1 from public.eva_identity_profiles i where i.user_id = v_user)
      or exists(select 1 from private.eva_patient_auth_accounts a where a.user_id = v_user)
      or exists(select 1 from public.eva_client_auth_links l where l.user_id = v_user)
    ) then
      return jsonb_build_object('discarded', false);
    end if;
    begin
      update private.eva_patient_self_registration_challenges c set expires_at = now()
        where c.status = 'NATIVE_PENDING' and c.id in (
          select n.challenge_id from private.eva_patient_registration_native n
          where n.challenge_id = v_challenge or n.user_id = v_user);
      update private.eva_patient_registration_native n set expires_at = now()
        where n.challenge_id = v_challenge or n.user_id = v_user;
      perform public.eva_patient_self_registration_expire_and_scrub(200);
      if v_user is not null then
        -- A reserva expirada guarda só hashes; sem o vínculo, a chave estrangeira solta o usuário.
        update private.eva_patient_registration_native n set user_id = null where n.user_id = v_user;
        delete from auth.users u where u.id = v_user;
      end if;
    exception when others then
      -- Erro do banco, não conta real: nada foi apagado e o app pode pedir de novo.
      return jsonb_build_object('discarded', false, 'failed', true);
    end;
    return jsonb_build_object('discarded', true);
  end if;

  if p_action = 'release_push' then
    -- Conta antiga sem celular entrou neste aparelho: o BFF ainda não sabe o id dela, então
    -- o push de quem estava aqui sai sem comparar dono. Falha nunca impede a entrada.
    if coalesce(p_payload->>'device_hash', '') !~ v_hex then
      raise exception 'patient_mobile_invalid' using errcode = '22023';
    end if;
    begin
      delete from private.eva_patient_push_devices d where d.device_hash = p_payload->>'device_hash';
    exception when others then
      null;
    end;
    return jsonb_build_object('released', true);
  end if;

  if p_action = 'rate' then
    if coalesce(p_payload->>'bucket_hash', '') !~ v_hex then
      raise exception 'patient_mobile_invalid' using errcode = '22023';
    end if;
    -- Uma contagem por vez em cada balde: sem isto, pedidos em paralelo leem a mesma
    -- contagem e passam todos do teto.
    perform pg_advisory_xact_lock(hashtextextended(p_payload->>'bucket_hash', 0));
    -- mode: 'check' só lê o saldo e 'record' só gasta (o PIN gasta apenas quando erra).
    if p_payload->>'mode' = 'record' then
      insert into private.eva_patient_mobile_rate_events(bucket_hash)
        values (p_payload->>'bucket_hash');
      return jsonb_build_object('allowed', true);
    end if;
    select count(*) into v_count from private.eva_patient_mobile_rate_events r
      where r.bucket_hash = p_payload->>'bucket_hash'
        and r.created_at > now() - make_interval(secs => (p_payload->>'window')::integer);
    if v_count >= (p_payload->>'limit')::integer then
      return jsonb_build_object('allowed', false);
    end if;
    if p_payload->>'mode' is distinct from 'check' then
      insert into private.eva_patient_mobile_rate_events(bucket_hash)
        values (p_payload->>'bucket_hash');
    end if;
    return jsonb_build_object('allowed', true);
  end if;

  raise exception 'patient_mobile_invalid' using errcode = '22023';
end;
$$;
revoke all on function public.eva_patient_mobile_session_command(text, jsonb)
  from public, anon, authenticated;
grant execute on function public.eva_patient_mobile_session_command(text, jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
