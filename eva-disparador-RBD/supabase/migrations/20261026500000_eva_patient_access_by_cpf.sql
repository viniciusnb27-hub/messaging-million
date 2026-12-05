-- Portal do paciente: acesso por CPF para as contas antigas sem celular.
--
-- Regra do dono: na Eva não existe conta de paciente sem celular confirmado.
-- As poucas contas ativas criadas antes dessa regra (sem celular, com e-mail
-- confirmado) ficam numa lista fechada, preenchida só por esta migration:
--   * pedido de código pelo CPF de uma conta da lista: o código vai para o
--     e-mail já confirmado da conta (nunca para um contato digitado agora);
--   * depois do código, a conta só pode cadastrar o celular: o portal pede o
--     número, envia um código por WhatsApp para ele e só grava após a
--     confirmação. Até lá, o portão da sessão (eva_patient_auth_session_gate)
--     continua fechado, então nenhuma tela ou RPC do portal abre;
--   * com o celular confirmado a conta sai da lista de pendentes e segue a
--     regra normal (WhatsApp; PIN novo criado pelo próprio paciente).
-- Contas com celular confirmado: o código continua indo pelo WhatsApp. Se a
-- conta tiver e-mail confirmado, o mesmo código vai também por e-mail, só como
-- redundância (o hook de envio recebe o endereço junto da rota).
-- O e-mail nunca é canal de cadastro novo, e nada aqui cria conta ou PIN.
--
-- Códigos próprios (e-mail e cadastro do celular): o BFF gera o código e
-- manda só HMAC(pepper, desafio:código); o banco guarda e compara apenas esse
-- HMAC. Limites: 3 pedidos por hora por CPF/conta, 5 por navegador, 20 por IP
-- e 60 segundos entre pedidos da mesma conta (os mesmos do código WhatsApp);
-- no máximo 5 tentativas por código; validade de 10 minutos.
--
-- Guardas novas: nenhuma conta do portal (private.eva_patient_auth_accounts)
-- nasce sem celular confirmado, salvo uma conta antiga da lista em
-- regularização; e todo perfil de paciente criado pelos cadastros do portal
-- precisa ter celular. As linhas antigas não são revalidadas.
--
-- Flag eva.patient_auth_email_code (desligada): sem ela, nada muda.
-- dono: Diretoria (o dono liga o código por e-mail das contas antigas e a cópia por e-mail).
--
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas do schema
-- private e auth.users, sem GRANT para ninguém, como o restante do comando de
-- acesso do paciente (eva_patient_auth_command). Execução só para service_role
-- (o BFF do paciente e as Edges de envio); os auxiliares não têm GRANT algum.
begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.patient_auth_email_code',false)
on conflict(flag_key) do nothing;

-- Lista fechada das contas antigas sem celular. Só esta migration a preenche.
create table private.eva_patient_auth_legacy_email_accounts(
  user_id uuid primary key references auth.users(id) on delete cascade,
  empresa_id uuid references public.crm_empresas(id),
  listed_at timestamptz not null default now(),
  regularized_at timestamptz
);
alter table private.eva_patient_auth_legacy_email_accounts enable row level security;
create policy eva_patient_auth_legacy_email_accounts_none on private.eva_patient_auth_legacy_email_accounts
  for all using (false) with check (false);
revoke all on private.eva_patient_auth_legacy_email_accounts from public,anon,authenticated,service_role;

insert into private.eva_patient_auth_legacy_email_accounts(user_id)
select u.id from auth.users u
  join public.eva_identity_profiles i on i.user_id=u.id
  join public.profiles p on p.id=u.id
 where i.eva_role='client' and i.status='active' and p.active
   and u.phone_confirmed_at is null and coalesce(u.phone,'')=''
   and u.email_confirmed_at is not null and coalesce(u.email,'')<>''
   and not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client')
   and not exists(select 1 from public.crm_empresa_members m where m.user_id=u.id and m.role::text<>'client')
on conflict(user_id) do nothing;

-- Canal do código e HMAC do código próprio (só o canal EMAIL usa).
alter table private.eva_patient_auth_challenges
  add column delivery_channel text not null default 'WHATSAPP'
    check (delivery_channel in ('WHATSAPP','EMAIL')),
  add column otp_hmac text check (otp_hmac is null or otp_hmac ~ '^[0-9a-f]{64}$'),
  add constraint eva_patient_auth_challenges_email_otp
    check (delivery_channel<>'EMAIL' or (otp_hmac is not null and user_id is not null));

-- Cadastro do celular depois de entrar pelo e-mail.
create table private.eva_patient_auth_phone_enrollments(
  token_hash text primary key check (token_hash ~ '^[0-9a-f]{64}$'),
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id),
  device_hash text not null check (device_hash ~ '^[0-9a-f]{64}$'),
  ip_hash text not null check (ip_hash ~ '^[0-9a-f]{64}$'),
  phone text not null check (phone ~ '^55[1-9]{2}9[0-9]{8}$'),
  otp_hmac text not null check (otp_hmac ~ '^[0-9a-f]{64}$'),
  status text not null default 'REQUESTED'
    check (status in ('REQUESTED','SENDING','SENT','FAILED','VERIFIED','CONSUMED')),
  attempts integer not null default 0 check (attempts between 0 and 5),
  lease uuid,
  verified_at timestamptz,
  outbox_id uuid references public.message_delivery_outbox(id),
  created_at timestamptz not null default clock_timestamp(),
  expires_at timestamptz not null default clock_timestamp() + interval '10 minutes'
);
create index eva_patient_auth_phone_enrollments_user_idx on private.eva_patient_auth_phone_enrollments(user_id,created_at desc);
create index eva_patient_auth_phone_enrollments_ip_idx on private.eva_patient_auth_phone_enrollments(ip_hash,created_at desc);
alter table private.eva_patient_auth_phone_enrollments enable row level security;
create policy eva_patient_auth_phone_enrollments_none on private.eva_patient_auth_phone_enrollments
  for all using (false) with check (false);
revoke all on private.eva_patient_auth_phone_enrollments from public,anon,authenticated,service_role;

-- Conta antiga da lista que ainda não confirmou celular.
create function private.eva_patient_auth_legacy_email_pending(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select exists(select 1 from private.eva_patient_auth_legacy_email_accounts x
    join auth.users u on u.id=x.user_id
    join public.eva_identity_profiles i on i.user_id=u.id
    join public.profiles p on p.id=u.id
    where x.user_id=p_user and x.regularized_at is null
      and u.phone_confirmed_at is null and coalesce(u.phone,'')=''
      and u.email_confirmed_at is not null
      and coalesce(u.email,'') ~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$'
      and coalesce(u.banned_until,now()-interval '1 second')<now()
      and p.active and i.status='active' and i.eva_role='client'
      and not exists(select 1 from public.user_roles r where r.user_id=u.id and r.role::text<>'client')
      and not exists(select 1 from public.crm_empresa_members m where m.user_id=u.id and m.role::text<>'client')
      and not private.eva_patient_principal_classified(u.id));
$$;
revoke all on function private.eva_patient_auth_legacy_email_pending(uuid) from public,anon,authenticated,service_role;

-- Conta antiga ainda em regularização: pendente, ou já com o número em Auth
-- mas sem a confirmação gravada aqui (resposta perdida no meio do passo).
-- Só os passos do celular e a sessão do aparelho usam este estado.
create function private.eva_patient_auth_legacy_email_open(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select private.eva_patient_auth_legacy_email_pending(p_user)
    or (exists(select 1 from private.eva_patient_auth_legacy_email_accounts x where x.user_id=p_user and x.regularized_at is null)
      and exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=p_user)
      and not private.eva_patient_principal_classified(p_user)
      and not private.eva_patient_auth_eligible(p_user));
$$;
revoke all on function private.eva_patient_auth_legacy_email_open(uuid) from public,anon,authenticated,service_role;

-- Nenhuma conta nova do portal nasce sem celular confirmado.
create function private.eva_patient_auth_account_requires_phone()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if exists(select 1 from auth.users u where u.id=new.user_id and u.phone_confirmed_at is not null
      and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') ~ '^[0-9]{10,15}$')
    or private.eva_patient_auth_legacy_email_pending(new.user_id) then
    return new;
  end if;
  raise exception 'patient_account_phone_required' using errcode='23514';
end;
$$;
revoke all on function private.eva_patient_auth_account_requires_phone() from public,anon,authenticated,service_role;
create trigger eva_patient_auth_account_requires_phone
  before insert on private.eva_patient_auth_accounts
  for each row execute function private.eva_patient_auth_account_requires_phone();

-- Perfis criados pelos cadastros do portal sempre têm celular.
create function private.eva_patient_identity_requires_phone()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if regexp_replace(coalesce(new.phone,''),'[^0-9]','','g') ~ '^[0-9]{10,15}$' then return new; end if;
  raise exception 'patient_identity_phone_required' using errcode='23514';
end;
$$;
revoke all on function private.eva_patient_identity_requires_phone() from public,anon,authenticated,service_role;
create trigger eva_patient_identity_requires_phone
  before insert on public.eva_identity_profiles
  for each row when (new.eva_role='client'
    and new.identity_source in ('portal_self_registration','patient_separate_principal'))
  execute function private.eva_patient_identity_requires_phone();

-- Depois de confirmar o celular, a conta antiga vale como as demais: elegível
-- e no escopo da empresa em que regularizou. Patch por fragmento exato (mesma
-- técnica de 20261011032236): OID, dono, GRANTs e modo de segurança conferidos.
create function private.eva_patient_access_by_cpf_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'patient_scope_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
    or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
    or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'patient_scope_security_changed: %',p_target; end if;
end;
$$;
revoke all on function private.eva_patient_access_by_cpf_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_patient_access_by_cpf_patch('private.eva_patient_auth_eligible(uuid)',
 $old$(i.identity_source='portal_self_registration'$old$,
 $new$(i.identity_source='portal_self_registration'
        or exists(select 1 from private.eva_patient_auth_legacy_email_accounts legacy where legacy.user_id=u.id)$new$);
select private.eva_patient_access_by_cpf_patch('private.eva_patient_auth_scoped(uuid,uuid)',
 $old$(exists(select 1 from public.eva_client_auth_links l where l.user_id=p_user and l.empresa_id=p_empresa and l.status='ACTIVE')$old$,
 $new$(exists(select 1 from private.eva_patient_auth_legacy_email_accounts legacy where legacy.user_id=p_user and legacy.empresa_id=p_empresa)
   or exists(select 1 from public.eva_client_auth_links l where l.user_id=p_user and l.empresa_id=p_empresa and l.status='ACTIVE')$new$);
drop function private.eva_patient_access_by_cpf_patch(regprocedure,text,text);

alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_access_by_cpf;
revoke all on function private.eva_patient_auth_command_pre_access_by_cpf(text,jsonb) from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash';
  v_identifier text:=regexp_replace(coalesce(p_payload->>'identifier',''),'[^0-9]','','g');
  v_browser text:=p_payload->>'browser_hash';
  v_ip text:=p_payload->>'ip_hash';
  v_hmac text:=p_payload->>'otp_hmac';
  v_phone text; v_email text; v_user uuid; v_empresa uuid; v_lease uuid; v_session uuid; v_outbox uuid;
  v_route record; v_result jsonb;
  n private.eva_patient_auth_challenges%rowtype;
  d private.eva_patient_auth_devices%rowtype;
  e private.eva_patient_auth_phone_enrollments%rowtype;
begin
  if coalesce(auth.jwt()->>'role','') is distinct from 'service_role' then
    raise exception 'patient_auth_denied' using errcode='42501'; end if;

  -- Cópia por e-mail do código do WhatsApp: só para conta elegível com e-mail
  -- confirmado, com a flag ligada na empresa do desafio.
  if p_action='hook_claim' then
    v_result:=private.eva_patient_auth_command_pre_access_by_cpf(p_action,p_payload);
    if v_result ? 'outbox_id' and coalesce(p_payload->>'user_id','') ~ '^[0-9a-f-]{36}$' then
      v_user:=(p_payload->>'user_id')::uuid;
      select c.empresa_id into v_empresa from private.eva_patient_auth_challenges c
        where c.user_id=v_user and c.status='SENDING' order by c.created_at desc limit 1;
      select u.email into v_email from auth.users u where u.id=v_user and u.email_confirmed_at is not null
        and coalesce(u.email,'') ~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$';
      if v_email is not null and v_empresa is not null
        and private.eva_patient_plan_flag(v_empresa,'eva.patient_auth_email_code')
        and private.eva_patient_auth_eligible(v_user) then
        v_result:=v_result||jsonb_build_object('email',v_email);
      end if;
    end if;
    return v_result;
  end if;

  -- Pedido de código pelo CPF de uma conta antiga sem celular: e-mail confirmado.
  if p_action='request' and coalesce(v_hmac,'') ~ '^[0-9a-f]{64}$' and v_identifier ~ '^[0-9]{11}$'
    and coalesce(private.eva_clinic_valid_cpf(v_identifier),false)
    and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$' and coalesce(v_browser,'') ~ '^[0-9a-f]{64}$'
    and coalesce(v_ip,'') ~ '^[0-9a-f]{64}$' and coalesce(p_payload->>'identifier_hash','') ~ '^[0-9a-f]{64}$'
    and exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    v_user:=private.eva_patient_auth_resolve_identifier(v_identifier);
    if v_user is not null and private.eva_patient_auth_legacy_email_pending(v_user) then
      select r.* into v_route from private.eva_patient_self_registration_active_route() r
        join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
        where cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text
          and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
      if v_route.empresa_id is not null and private.eva_patient_plan_flag(v_route.empresa_id,'eva.patient_auth_email_code') then
        if (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour'
            and (c.identifier_hash=p_payload->>'identifier_hash' or c.user_id=v_user))>=3
          or (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour' and c.browser_hash=v_browser)>=5
          or (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour' and c.ip_hash=v_ip)>=20
          or exists(select 1 from private.eva_patient_auth_challenges c where c.user_id=v_user and c.created_at>now()-interval '60 seconds') then
          return '{}'::jsonb;
        end if;
        insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash,delivery_channel,otp_hmac)
          values(v_hash,v_user,v_route.empresa_id,p_payload->>'identifier_hash',v_browser,v_ip,'EMAIL',v_hmac);
        update private.eva_patient_auth_legacy_email_accounts set empresa_id=coalesce(empresa_id,v_route.empresa_id) where user_id=v_user;
        perform private.eva_patient_auth_record(v_user,v_route.empresa_id,'email_otp_requested',substring(v_hash from 1 for 32)::uuid,1);
        return jsonb_build_object('channel','email');
      end if;
    end if;
    return private.eva_patient_auth_command_pre_access_by_cpf(p_action,p_payload);
  end if;

  -- Envio do código por e-mail (Edge eva-patient-auth-send-code).
  if p_action in ('email_claim','email_finish') then
    select * into n from private.eva_patient_auth_challenges where token_hash=v_hash and delivery_channel='EMAIL' for update;
    if not found then return '{}'::jsonb; end if;
    if p_action='email_claim' then
      if n.status<>'REQUESTED' or n.created_at<=now()-interval '60 seconds' or n.expires_at<=now()
        or not private.eva_patient_auth_legacy_email_pending(n.user_id) then return '{}'::jsonb; end if;
      select u.email into v_email from auth.users u where u.id=n.user_id;
      update private.eva_patient_auth_challenges set status='SENDING' where token_hash=v_hash;
      return jsonb_build_object('email',v_email);
    end if;
    if n.status<>'SENDING' then return '{}'::jsonb; end if;
    update private.eva_patient_auth_challenges set status=case when p_payload->>'confirmed'='true' then 'SENT' else 'FAILED' end
      where token_hash=v_hash;
    return jsonb_build_object('completed',true);
  end if;

  -- Conferência do código por e-mail. O código errado gasta uma tentativa.
  if p_action in ('verify_reserve','verify_fail','verify_complete') and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$' then
    select * into n from private.eva_patient_auth_challenges where token_hash=v_hash and delivery_channel='EMAIL' for update;
    if not found then return private.eva_patient_auth_command_pre_access_by_cpf(p_action,p_payload); end if;
    if n.expires_at<=now() or n.browser_hash is distinct from v_browser
      or not private.eva_patient_auth_legacy_email_pending(n.user_id) then return '{}'::jsonb; end if;
    if p_action='verify_reserve' then
      if n.status='CONSUMED' or n.attempts>=5 or (n.status='VERIFYING' and n.verify_lease_until>now()) then return '{}'::jsonb; end if;
      if coalesce(v_hmac,'') !~ '^[0-9a-f]{64}$' or v_hmac is distinct from n.otp_hmac then
        update private.eva_patient_auth_challenges set attempts=attempts+1 where token_hash=v_hash;
        return '{}'::jsonb;
      end if;
      v_lease:=gen_random_uuid();
      update private.eva_patient_auth_challenges set status='VERIFYING',attempts=attempts+1,verify_lease=v_lease,
        verify_lease_until=now()+interval '30 seconds' where token_hash=v_hash;
      select u.email into v_email from auth.users u where u.id=n.user_id;
      return jsonb_build_object('channel','email','email',v_email,'user_id',n.user_id,'lease',v_lease);
    end if;
    if n.status<>'VERIFYING' or n.verify_lease::text is distinct from p_payload->>'lease'
      or n.verify_lease_until<=now() then return '{}'::jsonb; end if;
    if p_action='verify_fail' then
      update private.eva_patient_auth_challenges set status='SENT',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
      return '{}'::jsonb;
    end if;
    v_session:=case when coalesce(p_payload->>'native_session_id','') ~ '^[0-9a-f-]{36}$' then (p_payload->>'native_session_id')::uuid end;
    if v_session is null or p_payload->>'user_id' is distinct from n.user_id::text
      or not coalesce(private.eva_patient_identity_cpf(n.user_id)=p_payload->>'cpf_digits',false)
      or not exists(select 1 from auth.sessions s join auth.mfa_amr_claims amr on amr.session_id=s.id
        where s.id=v_session and s.user_id=n.user_id and s.created_at>=n.created_at
          and (s.not_after is null or s.not_after>now())
          and amr.authentication_method in ('otp','magiclink') and amr.created_at>=n.created_at)
      or exists(select 1 from private.eva_patient_auth_devices x where x.native_session_id=v_session)
      or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
      or exists(select 1 from private.eva_patient_auth_devices x where x.token_hash=p_payload->>'device_hash')
      or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000 then
      return '{}'::jsonb;
    end if;
    insert into private.eva_patient_auth_accounts(user_id,empresa_id) values(n.user_id,n.empresa_id)
      on conflict(user_id) do update set failed_pin_attempts=0;
    update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,unlocked_until=now(),version=version+1
      where token_hash=p_payload->>'previous_device_hash' and user_id=n.user_id and revoked_at is null;
    insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext)
      values(p_payload->>'device_hash',n.user_id,v_session,p_payload->>'proof_hash',p_payload->>'ciphertext');
    update private.eva_patient_auth_challenges set status='CONSUMED',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
    -- Mesma regra do código do WhatsApp: um código conferido libera o PIN pausado deste CPF.
    if coalesce(p_payload->>'pin_identifier_hash','') ~ '^[0-9a-f]{64}$' then
      insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,user_id,outcome)
        values(p_payload->>'pin_identifier_hash',repeat('0',64),v_browser,n.user_id,'RESET');
    end if;
    perform private.eva_patient_auth_record(n.user_id,n.empresa_id,'email_otp_verified',v_session,1);
    return jsonb_build_object('completed',true,'phone_required',true,'unlocked_until',now()+interval '15 minutes',
      'pin_configured',exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=n.user_id and a.pin_hash is not null));
  end if;

  -- Aparelho de conta antiga que entrou pelo e-mail e ainda não confirmou o
  -- celular: a sessão existe só para o cadastro do celular.
  if p_action in ('session','logout','lock','refresh_reserve','refresh_complete') and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$' then
    select * into d from private.eva_patient_auth_devices where token_hash=v_hash;
    if found and private.eva_patient_auth_legacy_email_open(d.user_id) then
      select * into d from private.eva_patient_auth_devices where token_hash=v_hash for update;
      if d.revoked_at is not null or d.expires_at<=now() then return '{}'::jsonb; end if;
      if p_action='logout' then
        update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1
          where token_hash=v_hash;
        return jsonb_build_object('completed',true,'ciphertext',d.ciphertext);
      end if;
      if p_action='lock' then
        update private.eva_patient_auth_devices set unlocked_until=now(),version=version+1 where token_hash=v_hash;
        return jsonb_build_object('completed',true);
      end if;
      if p_action='session' and d.unlocked_until>now()
        and exists(select 1 from auth.sessions s where s.id=d.native_session_id and s.user_id=d.user_id
          and (s.not_after is null or s.not_after>now())) then
        return jsonb_build_object('state','phone_required','user_id',d.user_id,'pin_configured',false,
          'native_session_id',d.native_session_id,'unlocked_until',d.unlocked_until);
      end if;
      return '{}'::jsonb;
    end if;
    return private.eva_patient_auth_command_pre_access_by_cpf(p_action,p_payload);
  end if;

  -- Cadastro do celular: código próprio por WhatsApp para o número digitado.
  if p_action in ('phone_enroll_request','phone_enroll_verify','phone_enroll_complete') then
    if coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(v_hash,'') !~ '^[0-9a-f]{64}$' then return '{}'::jsonb; end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    select * into d from private.eva_patient_auth_devices where token_hash=p_payload->>'device_hash' for update;
    if not found or d.revoked_at is not null or d.expires_at<=now() or d.unlocked_until<=now()
      or not private.eva_patient_auth_legacy_email_open(d.user_id)
      or not exists(select 1 from auth.sessions s where s.id=d.native_session_id and s.user_id=d.user_id
        and (s.not_after is null or s.not_after>now())) then return '{}'::jsonb; end if;
    select empresa_id into v_empresa from private.eva_patient_auth_accounts where user_id=d.user_id;
    if v_empresa is null or not private.eva_patient_plan_flag(v_empresa,'eva.patient_auth_email_code') then return '{}'::jsonb; end if;
    if p_action='phone_enroll_request' then
      v_phone:=coalesce(p_payload->>'phone','');
      if v_phone !~ '^55[1-9]{2}9[0-9]{8}$' or coalesce(v_hmac,'') !~ '^[0-9a-f]{64}$' or coalesce(v_ip,'') !~ '^[0-9a-f]{64}$' then
        return '{}'::jsonb; end if;
      if (select count(*) from private.eva_patient_auth_phone_enrollments x where x.user_id=d.user_id and x.created_at>now()-interval '1 hour')>=3
        or (select count(*) from private.eva_patient_auth_phone_enrollments x where x.ip_hash=v_ip and x.created_at>now()-interval '1 hour')>=20
        or exists(select 1 from private.eva_patient_auth_phone_enrollments x where x.user_id=d.user_id and x.created_at>now()-interval '60 seconds') then
        return jsonb_build_object('state','rate_limited');
      end if;
      if exists(select 1 from auth.users u where u.id<>d.user_id and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=v_phone)
        or exists(select 1 from public.eva_identity_profiles i where i.user_id<>d.user_id
          and regexp_replace(coalesce(i.phone,''),'[^0-9]','','g') in (v_phone,substring(v_phone from 3))) then
        return jsonb_build_object('state','phone_in_use');
      end if;
      insert into private.eva_patient_auth_phone_enrollments(token_hash,user_id,empresa_id,device_hash,ip_hash,phone,otp_hmac)
        values(v_hash,d.user_id,v_empresa,d.token_hash,v_ip,v_phone,v_hmac);
      return jsonb_build_object('state','requested');
    end if;
    select * into e from private.eva_patient_auth_phone_enrollments where token_hash=v_hash for update;
    if not found or e.user_id<>d.user_id or e.device_hash<>d.token_hash or e.expires_at<=now() then return '{}'::jsonb; end if;
    if p_action='phone_enroll_verify' then
      if e.status not in ('REQUESTED','SENDING','SENT','FAILED','VERIFIED') or e.attempts>=5 then return '{}'::jsonb; end if;
      if coalesce(v_hmac,'') !~ '^[0-9a-f]{64}$' or v_hmac is distinct from e.otp_hmac then
        update private.eva_patient_auth_phone_enrollments set attempts=attempts+1 where token_hash=v_hash;
        return '{}'::jsonb;
      end if;
      v_lease:=gen_random_uuid();
      update private.eva_patient_auth_phone_enrollments set status='VERIFIED',attempts=attempts+1,lease=v_lease,verified_at=clock_timestamp()
        where token_hash=v_hash;
      return jsonb_build_object('user_id',e.user_id,'phone','+'||e.phone,'lease',v_lease);
    end if;
    -- phone_enroll_complete: o BFF já gravou o número confirmado em Auth.
    if e.status<>'VERIFIED' or e.lease::text is distinct from p_payload->>'lease'
      or e.verified_at<=clock_timestamp()-interval '60 seconds'
      or not exists(select 1 from auth.users u where u.id=e.user_id and u.phone_confirmed_at is not null
        and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=e.phone) then return '{}'::jsonb; end if;
    update public.eva_identity_profiles set phone=e.phone where user_id=e.user_id;
    update private.eva_patient_auth_legacy_email_accounts set regularized_at=clock_timestamp(),empresa_id=coalesce(empresa_id,e.empresa_id)
      where user_id=e.user_id;
    update private.eva_patient_auth_phone_enrollments set status='CONSUMED',lease=null where token_hash=v_hash;
    -- O código do WhatsApp neste aparelho vale como o do login: permite criar o PIN nos próximos 10 minutos.
    update private.eva_patient_auth_devices set otp_verified_at=now(),unlocked_until=greatest(unlocked_until,now()+interval '15 minutes'),
      version=version+1 where token_hash=d.token_hash;
    perform private.eva_patient_auth_record(e.user_id,e.empresa_id,'phone_enrolled',d.native_session_id,1);
    return jsonb_build_object('completed',true,
      'pin_configured',exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=e.user_id and a.pin_hash is not null));
  end if;

  -- Envio do código do celular (Edge eva-patient-auth-send-code).
  if p_action in ('phone_enroll_claim','phone_enroll_finish') then
    select * into e from private.eva_patient_auth_phone_enrollments where token_hash=v_hash for update;
    if not found then return '{}'::jsonb; end if;
    if p_action='phone_enroll_claim' then
      if e.status<>'REQUESTED' or e.created_at<=now()-interval '60 seconds' or e.expires_at<=now() then return '{}'::jsonb; end if;
      select r.* into v_route from private.eva_patient_self_registration_active_route() r
        join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
        where r.empresa_id=e.empresa_id and cfg.metadata->>'patientRegistrationDeviceId'=r.device_id::text
          and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
      if v_route.device_id is null then
        update private.eva_patient_auth_phone_enrollments set status='FAILED' where token_hash=v_hash;
        return '{}'::jsonb;
      end if;
      insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
        values(null,v_route.device_id,'clinic_first_access_otp','patient-phone-enroll:'||v_hash,
          'Código de confirmação do celular no Portal MobiMedical','sending',1,now()) returning id into v_outbox;
      update private.eva_patient_auth_phone_enrollments set status='SENDING',outbox_id=v_outbox where token_hash=v_hash;
      return jsonb_build_object('phone','+'||e.phone,'device_id',v_route.device_id,'instance_name',v_route.instance_name,
        'api_url',v_route.api_url,'outbox_id',v_outbox);
    end if;
    if e.status<>'SENDING' then return '{}'::jsonb; end if;
    update public.message_delivery_outbox set status=case when p_payload->>'confirmed'='true' then 'sent' else 'delivery_unknown' end,
      provider_message_id=case when p_payload->>'confirmed'='true' then left(p_payload->>'message_id',200) end,
      sent_at=case when p_payload->>'confirmed'='true' then now() end,updated_at=now()
      where id=e.outbox_id and status='sending';
    update private.eva_patient_auth_phone_enrollments set status=case when p_payload->>'confirmed'='true' then 'SENT' else 'FAILED' end
      where token_hash=v_hash;
    return jsonb_build_object('completed',true);
  end if;

  return private.eva_patient_auth_command_pre_access_by_cpf(p_action,p_payload);
end;
$$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;

notify pgrst,'reload schema';
commit;
