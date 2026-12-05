-- Equipe: o mesmo usuário com 2 permissões; CPF já cadastrado nunca trava; cortesia
-- permanente do C-Level (decisões do dono, 27/10).
--
-- 1. Primeiro acesso pelo celular do cadastro (qualquer identidade com o CPF: paciente, equipe
--    ou C-Level). Quando o login ou o cadastro do portal batem num CPF que já existe e a conta
--    não entra pelo fluxo normal (celular do Auth vazio ou não confirmado, ou identidade de
--    equipe), o código vai pelo WhatsApp SÓ para um número do cadastro (auth.users.phone ou
--    eva_identity_profiles.phone): o número digitado no cadastro, se for um deles; senão o do
--    cadastro (o portal mostra "terminado em XX"). Sem número no cadastro: nenhum código. O
--    número digitado que não é do cadastro nunca recebe código. Mesmos limites, rota dedicada,
--    hook nativo do Auth e respostas neutras do login.
--    * O celular só fica confirmado pelo verifyOtp nativo do GoTrue; a conclusão exige uma
--      sessão OTP nova, criada depois do pedido. Então: o número confirmado vira o da
--      identidade, a conta de paciente nasce sem PIN (a pessoa cria um PIN novo) e a sessão
--      do portal abre.
--    * Um usuário órfão de um cadastro do portal que falhou (sem perfil, identidade, papel,
--      conta ou vínculo) e que segura o mesmo número perde só o número, para o Auth poder
--      mandar o código à conta certa.
-- 2. Equipe como paciente (private.eva_clevel_patient_aliases): toda identidade de equipe
--    ativa (private.eva_collaborator_eligible) usa o mesmo usuário do Auth na equipe (CRM, sem
--    mudança) e como paciente no portal. O alias nasce PENDING no primeiro pedido de código e
--    vira ACTIVE só com o OTP. O cliente do CRM é o vínculo que já existe ou o único lead com o
--    mesmo celular e o mesmo CPF no provedor e no financeiro; sem ele, o portal reconcilia como
--    para qualquer paciente (eva_patient_plan_scope). Quem tem paciente separado
--    (eva_patient_principal_*) segue nele.
--    * Sessões separadas: a sessão de paciente é a sessão nativa registrada como aparelho do
--      portal e só anda com o cookie e a prova do BFF. A sessão de equipe (senha) não é tocada
--      pelo portão do paciente e nunca vira paciente. Na sessão de paciente o usuário perde
--      toda autoridade de equipe (eva_is_member e eva_is_c_level_owner respondem false), então
--      o portal só enxerga o próprio cliente. Uma sessão de código por celular que não virou
--      aparelho (ex.: verifyOtp direto no Auth) é negada em tudo.
--    * O PIN do alias nunca troca a senha do Auth (o login da equipe): o PIN fica na conta,
--      gravado na sessão atual do aparelho; CPF + PIN em outro navegador abre a sessão por link
--      de uso único do e-mail confirmado (nada é enviado).
-- 3. Cortesia permanente só do C-Level: enquanto o usuário tiver o papel c_level, alias ACTIVE e
--    o vínculo ACTIVE com o cliente, o estado financeiro desse cliente é PAGANTE, LSX Individual
--    203, billingMode COURTESY, planLabel "Cortesia", cobertura até o fim do mês de São Paulo
--    (renova sozinha). Plano próprio pago ou atrasado governa. Sem contrato, parcela, cobrança,
--    Purchase ou conversão de anúncio (o evento do comando não está no mapa). Tirar o c_level
--    tira a cortesia na hora (estado ao vivo + gatilho que expira o direito de PA); a pessoa
--    segue paciente comum. A equipe sem c_level é paciente comum (plano pago ou a primeira
--    consulta grátis pelas regras de sempre).
--
-- SECURITY DEFINER (justificativa): as tabelas novas são private (RLS ligada, policy que nega
-- tudo, nenhum GRANT) e as funções leem auth.users, auth.sessions e as tabelas privadas do
-- portal; search_path vazio. A única RPC public (revogar o alias) só tem EXECUTE para
-- authenticated e service_role e autoriza por dentro; o resto não tem EXECUTE para a API.
-- Remendos por fragmento exato preservam OID, dono, ACL e atributos.
begin;

insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values('patient.clevel_alias.change','PATIENT','PRINCIPAL_BINDING','CUSTOM','org.manage','HIGH',false,false)
on conflict(command_type) do nothing;

create table private.eva_clevel_patient_aliases (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  status text not null default 'PENDING' check (status in ('PENDING','ACTIVE','REVOKED')),
  decision_command_id uuid not null references public.eva_commands(id),
  link_created boolean not null default false,
  activation_challenge text,
  native_session_id uuid,
  phone_verified_at timestamptz,
  activated_at timestamptz,
  revoked_at timestamptz,
  revoke_reason text,
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default clock_timestamp(),
  check (status<>'ACTIVE' or (native_session_id is not null and phone_verified_at is not null and activated_at is not null)),
  check ((status='REVOKED')=(revoked_at is not null))
);
create unique index eva_clevel_patient_aliases_user_uq on private.eva_clevel_patient_aliases(user_id) where status<>'REVOKED';
create index eva_clevel_patient_aliases_user_idx on private.eva_clevel_patient_aliases(user_id);
alter table private.eva_clevel_patient_aliases enable row level security;
create policy eva_clevel_patient_aliases_no_direct_access on private.eva_clevel_patient_aliases
  for all using (false) with check (false);
revoke all on private.eva_clevel_patient_aliases from public,anon,authenticated,service_role;

-- The decision facts never change; REVOKED is terminal; nothing is deleted.
create function private.eva_clevel_patient_aliases_guard()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
  if tg_op<>'UPDATE' or old.status='REVOKED'
    or (new.id,new.user_id,new.empresa_id,new.product_id,new.decision_command_id,new.created_at)
      is distinct from (old.id,old.user_id,old.empresa_id,old.product_id,old.decision_command_id,old.created_at)
    or (old.status='ACTIVE' and new.status='PENDING') then
    raise exception 'clevel_patient_alias_immutable' using errcode='42501';
  end if;
  new.updated_at:=clock_timestamp();
  return new;
end; $$;
revoke all on function private.eva_clevel_patient_aliases_guard() from public,anon,authenticated,service_role;
create trigger eva_clevel_patient_aliases_guard before update or delete on private.eva_clevel_patient_aliases
  for each row execute function private.eva_clevel_patient_aliases_guard();
create trigger eva_clevel_patient_aliases_no_truncate before truncate on private.eva_clevel_patient_aliases
  for each statement execute function private.eva_clinic_courtesy_append_only();

-- The first-access code of an identity that the normal login does not take: the exact
-- number of the record it goes to, and the kind of account it opens.
create table private.eva_patient_first_access (
  token_hash text primary key references private.eva_patient_auth_challenges(token_hash) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  empresa_id uuid not null references public.crm_empresas(id),
  kind text not null check (kind in ('STAFF','PATIENT')),
  phone text not null check (phone ~ '^55[1-9]{2}9[0-9]{8}$'),
  alias_id uuid references private.eva_clevel_patient_aliases(id),
  created_at timestamptz not null default clock_timestamp(),
  completed_at timestamptz
);
create index eva_patient_first_access_user_idx on private.eva_patient_first_access(user_id,created_at desc);
alter table private.eva_patient_first_access enable row level security;
create policy eva_patient_first_access_no_direct_access on private.eva_patient_first_access
  for all using (false) with check (false);
revoke all on private.eva_patient_first_access from public,anon,authenticated,service_role;

create unique index eva_clinic_entitlements_clevel_courtesy_uq
  on public.eva_clinic_entitlements(empresa_id,source_ref) where source_ref like 'clevel-courtesy:%';

-- Who holds the role. Only c_level gets the courtesy.
create function private.eva_clevel_patient_role_held(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_user is not null and exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text='c_level');
$$;
revoke all on function private.eva_clevel_patient_role_held(uuid) from public,anon,authenticated,service_role;

-- What the current JWT of an alias user is: null (not an alias user, or not this user's own
-- JWT), PATIENT (the native session of a portal device), OTHER (a code session that never
-- became a portal device: denied everywhere) or STAFF (password or any other staff login,
-- untouched by the patient gate).
create function private.eva_clevel_patient_jwt_kind(p_user uuid)
returns text language plpgsql stable security definer set search_path='' as $$
declare v_text text; v_sid uuid;
begin
  if p_user is null or coalesce(auth.role(),'')<>'authenticated' then return null; end if;
  if auth.uid() is distinct from p_user
    or not exists(select 1 from private.eva_clevel_patient_aliases a where a.user_id=p_user) then return null; end if;
  v_text:=auth.jwt()->>'session_id';
  if coalesce(v_text,'') !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then return 'STAFF'; end if;
  v_sid:=v_text::uuid;
  if exists(select 1 from private.eva_patient_auth_devices d where d.native_session_id=v_sid and d.user_id=p_user) then
    return 'PATIENT'; end if;
  if exists(select 1 from auth.mfa_amr_claims amr where amr.session_id=v_sid and amr.authentication_method='otp')
    and not exists(select 1 from auth.mfa_amr_claims amr where amr.session_id=v_sid and amr.authentication_method='password') then
    return 'OTHER'; end if;
  return 'STAFF';
end; $$;
revoke all on function private.eva_clevel_patient_jwt_kind(uuid) from public,anon,authenticated,service_role;

-- Staff authority is kept for every JWT except an alias user's patient/code session.
create function private.eva_clevel_patient_staff_authority(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select coalesce(private.eva_clevel_patient_jwt_kind(p_user),'STAFF')='STAFF';
$$;
revoke all on function private.eva_clevel_patient_staff_authority(uuid) from public,anon,authenticated,service_role;

-- A staff identity that may be a patient with the same user: active staff (collaborator),
-- valid and unique CPF, and no separate patient principal.
create function private.eva_clevel_patient_staff_ok(p_user uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_user is not null and coalesce(private.eva_collaborator_eligible(p_user),false)
    and exists(select 1 from public.eva_identity_profiles i where i.user_id=p_user and i.status='active'
      and i.eva_role<>'client' and coalesce(private.eva_clinic_valid_cpf(i.cpf_digits),false)
      and (select count(*) from public.eva_identity_profiles x where x.cpf_digits=i.cpf_digits)=1)
    and not exists(select 1 from auth.users u where u.id=p_user and (u.deleted_at is not null or coalesce(u.is_anonymous,false)))
    and not private.eva_patient_principal_classified(p_user)
    and not exists(select 1 from private.eva_patient_principal_bindings b
      where b.canonical_identity_user_id=p_user or b.patient_auth_user_id=p_user);
$$;
revoke all on function private.eva_clevel_patient_staff_ok(uuid) from public,anon,authenticated,service_role;

-- The patient scope of an ACTIVE alias. Under a user JWT it exists only for the portal device
-- session of that same user; the BFF (service role) and workers see it without a JWT. The
-- client is the ACTIVE link (null until the portal reconciles one).
create function private.eva_clevel_patient_scope(p_user uuid,p_empresa uuid default null)
returns table(alias_id uuid,empresa_id uuid,client_id uuid,product_id uuid,cpf_digits text)
language sql stable security definer set search_path='' as $$
  select a.id,a.empresa_id,
    (select l.client_id from public.eva_client_auth_links l where l.user_id=a.user_id and l.empresa_id=a.empresa_id and l.status='ACTIVE'),
    a.product_id,i.cpf_digits
  from private.eva_clevel_patient_aliases a
  join public.eva_identity_profiles i on i.user_id=a.user_id
  join auth.users u on u.id=a.user_id
  where p_user is not null and a.user_id=p_user and a.status='ACTIVE' and (p_empresa is null or a.empresa_id=p_empresa)
    and u.phone_confirmed_at is not null
    and private.eva_patient_principal_phone(u.phone)=private.eva_patient_principal_phone(i.phone)
    and not exists(select 1 from auth.users o where o.id<>a.user_id
      and private.eva_patient_principal_phone(o.phone)=private.eva_patient_principal_phone(i.phone))
    and not exists(select 1 from public.eva_client_auth_links l where l.user_id=a.user_id and l.empresa_id=a.empresa_id and l.status<>'ACTIVE')
    and private.eva_clevel_patient_staff_ok(a.user_id)
    and (coalesce(auth.role(),'')<>'authenticated' or private.eva_clevel_patient_jwt_kind(p_user)='PATIENT');
$$;
revoke all on function private.eva_clevel_patient_scope(uuid,uuid) from public,anon,authenticated,service_role;

-- The ACTIVE alias that gives the C-Level courtesy to a client, evaluated live (no JWT).
create function private.eva_clevel_courtesy_alias(p_empresa uuid,p_product uuid,p_client uuid)
returns uuid language sql stable security definer set search_path='' as $$
  select a.id from private.eva_clevel_patient_aliases a
  join public.profiles p on p.id=a.user_id and p.active
  join public.eva_client_auth_links l on l.user_id=a.user_id and l.empresa_id=a.empresa_id and l.client_id=p_client and l.status='ACTIVE'
  where a.empresa_id=p_empresa and a.product_id=p_product and a.status='ACTIVE'
    and private.eva_clevel_patient_role_held(a.user_id)
  limit 1;
$$;
revoke all on function private.eva_clevel_courtesy_alias(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- One audited command (and its event) per change. Not mapped to any ads conversion.
create function private.eva_clevel_patient_command(p_empresa uuid,p_product uuid,p_alias uuid,p_action text,p_actor uuid,p_payload jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_command uuid:=gen_random_uuid(); v_receipt jsonb;
begin
  v_receipt:=coalesce(p_payload,'{}'::jsonb)||jsonb_build_object('action',p_action,'aliasId',p_alias,'externalEffects',false);
  insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,reason_code,actor_user_id,result)
  values(v_command,p_empresa,p_product,'patient.clevel_alias.change','CLEVEL_PATIENT_ALIAS',p_alias,
    'clevel-patient-alias:'||p_action||':'||v_command::text,v_receipt,'EXECUTED','org.manage','HIGH',false,'WORKFLOW_AUTOMATION',p_actor,v_receipt);
  perform private.eva_emit_event_for_command(v_command,v_receipt);
  return v_command;
end; $$;
revoke all on function private.eva_clevel_patient_command(uuid,uuid,uuid,text,uuid,jsonb) from public,anon,authenticated,service_role;

-- The courtesy PA entitlement of a C-Level alias on its linked client; reopened when the
-- role comes back, expired when it goes.
create function private.eva_clevel_courtesy_sync(p_user uuid)
returns void language plpgsql security definer set search_path='' as $$
declare a private.eva_clevel_patient_aliases; v_client uuid;
begin
  select * into a from private.eva_clevel_patient_aliases where user_id=p_user and status<>'REVOKED';
  if a.id is null then return; end if;
  select l.client_id into v_client from public.eva_client_auth_links l
    where l.user_id=p_user and l.empresa_id=a.empresa_id and l.status='ACTIVE';
  if a.status='ACTIVE' and v_client is not null and private.eva_clevel_patient_role_held(p_user) then
    insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
      valid_from,valid_until,source_ref,metadata)
    values(a.empresa_id,a.product_id,v_client,'PA','ACTIVE',null,now(),null,'clevel-courtesy:'||a.id::text||':'||v_client::text,
      jsonb_build_object('clevelPatientAliasId',a.id))
    on conflict(empresa_id,source_ref) where source_ref like 'clevel-courtesy:%'
      do update set status='ACTIVE',valid_from=least(public.eva_clinic_entitlements.valid_from,now()),valid_until=null,updated_at=now();
  else
    update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,now()),updated_at=now()
      where empresa_id=a.empresa_id and source_ref like 'clevel-courtesy:'||a.id::text||':%' and status='ACTIVE';
  end if;
end; $$;
revoke all on function private.eva_clevel_courtesy_sync(uuid) from public,anon,authenticated,service_role;

-- Ends an alias: portal devices and native patient sessions, the courtesy PA and the link
-- the alias created. The staff identity, roles, password and staff sessions stay untouched.
create function private.eva_clevel_patient_alias_end(p_user uuid,p_reason text,p_actor uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare a private.eva_clevel_patient_aliases;
begin
  select * into a from private.eva_clevel_patient_aliases where user_id=p_user and status<>'REVOKED' for update;
  if a.id is null then return jsonb_build_object('status','NONE','externalEffects',false); end if;
  update private.eva_clevel_patient_aliases set status='REVOKED',revoked_at=clock_timestamp(),revoke_reason=left(p_reason,120)
    where id=a.id;
  update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,now()),updated_at=now()
    where empresa_id=a.empresa_id and source_ref like 'clevel-courtesy:'||a.id::text||':%' and status='ACTIVE';
  delete from auth.sessions s where s.user_id=p_user
    and exists(select 1 from private.eva_patient_auth_devices d where d.user_id=p_user and d.native_session_id=s.id);
  update private.eva_patient_auth_devices set revoked_at=coalesce(revoked_at,now()),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1
    where user_id=p_user;
  update private.eva_patient_auth_accounts set pin_hash=null,pin_change_lease=null,pin_change_lease_at=null where user_id=p_user;
  update private.eva_patient_auth_challenges set status='FAILED',verify_lease=null,verify_lease_until=null
    where user_id=p_user and status not in ('CONSUMED','FAILED');
  if a.link_created then
    update public.eva_client_auth_links set status='REVOKED',updated_at=now()
      where user_id=p_user and empresa_id=a.empresa_id and status='ACTIVE';
  end if;
  perform private.eva_clevel_patient_command(a.empresa_id,a.product_id,a.id,'revoke',p_actor,
    jsonb_build_object('status','REVOKED','reason',left(p_reason,120)));
  return jsonb_build_object('status','REVOKED','aliasId',a.id,'externalEffects',false);
end; $$;
revoke all on function private.eva_clevel_patient_alias_end(uuid,text,uuid) from public,anon,authenticated,service_role;

-- The staff user (own staff session), the C-Level owner or the service role ends an alias.
create function public.eva_clevel_patient_alias_revoke(p_user_id uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_service boolean:=coalesce(auth.role(),'')='service_role';
begin
  if not v_service and (auth.uid() is null or not private.eva_clevel_patient_staff_authority(auth.uid())
      or (auth.uid() is distinct from p_user_id and not coalesce(private.eva_is_c_level_owner(auth.uid()),false))) then
    raise exception 'clevel_patient_alias_denied' using errcode='42501'; end if;
  if p_user_id is null or length(btrim(coalesce(p_reason,''))) not between 10 and 500 then
    raise exception 'clevel_patient_alias_input_invalid' using errcode='22023'; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
  return private.eva_clevel_patient_alias_end(p_user_id,'MANUAL: '||btrim(p_reason),case when v_service then null else auth.uid() end);
end; $$;
revoke all on function public.eva_clevel_patient_alias_revoke(uuid,text) from public,anon;
grant execute on function public.eva_clevel_patient_alias_revoke(uuid,text) to authenticated,service_role;

-- The courtesy follows the role and the link.
create function private.eva_clevel_courtesy_on_role()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if tg_op in ('UPDATE','DELETE') and old.role::text='c_level' then perform private.eva_clevel_courtesy_sync(old.user_id); end if;
  if tg_op in ('INSERT','UPDATE') and new.role::text='c_level' then perform private.eva_clevel_courtesy_sync(new.user_id); end if;
  return null;
end; $$;
revoke all on function private.eva_clevel_courtesy_on_role() from public,anon,authenticated,service_role;
create trigger eva_clevel_courtesy_on_role after insert or delete or update of role,user_id on public.user_roles
  for each row execute function private.eva_clevel_courtesy_on_role();
create function private.eva_clevel_courtesy_on_link()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if exists(select 1 from private.eva_clevel_patient_aliases a where a.user_id=new.user_id) then
    perform private.eva_clevel_courtesy_sync(new.user_id); end if;
  return null;
end; $$;
revoke all on function private.eva_clevel_courtesy_on_link() from public,anon,authenticated,service_role;
create trigger eva_clevel_courtesy_on_link after insert or update of status,client_id on public.eva_client_auth_links
  for each row execute function private.eva_clevel_courtesy_on_link();

-- Courtesy: outermost financial layer. An own paid or overdue plan governs.
alter function private.eva_patient_plan_financial_state(uuid,uuid,uuid) rename to eva_patient_plan_financial_state_before_clevel;
revoke all on function private.eva_patient_plan_financial_state_before_clevel(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function private.eva_patient_plan_financial_state(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_clevel(p_empresa_id,p_product_id,p_client_id);
  v_alias uuid; today date:=(now() at time zone 'America/Sao_Paulo')::date; coverage timestamptz;
begin
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') and coalesce(state->>'billingMode','') not in ('COURTESY','TRIAL') then
    return state; end if;
  v_alias:=private.eva_clevel_courtesy_alias(p_empresa_id,p_product_id,p_client_id);
  if v_alias is null or not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then return state; end if;
  coverage:=(date_trunc('month',today)+interval '1 month')::date::timestamp at time zone 'America/Sao_Paulo';
  return jsonb_build_object('role','holder','contractId',null,'financialStatus','PAGANTE','canConsultPaid',true,
    'coverageUntil',coverage,'planCode','CORTESIA_C_LEVEL','planLabel','Cortesia','providerPlanId',to_jsonb(203),
    'billingMode','COURTESY','clevelCourtesy',true,'clevelPatientAliasId',v_alias,
    'version',encode(extensions.digest(jsonb_build_object('clevelPatientAliasId',v_alias,'status','PAGANTE',
      'coverageUntil',coverage,'clientId',p_client_id)::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- PA evidence: the alias entitlement, only while the live state is this courtesy.
create function private.eva_clevel_courtesy_pa_entitlement_ids(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns setof uuid language sql stable security definer set search_path='' as $$
  select ent.id from private.eva_clevel_patient_aliases a
    join public.eva_clinic_entitlements ent on ent.empresa_id=a.empresa_id and ent.product_id=a.product_id
      and ent.client_id=p_client_id and ent.source_ref='clevel-courtesy:'||a.id::text||':'||p_client_id::text
      and ent.entitlement_type='PA' and ent.status='ACTIVE' and ent.valid_from<=now()
      and (ent.valid_until is null or ent.valid_until>=now())
    cross join lateral (select private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,p_client_id) s) st
    where a.empresa_id=p_empresa_id and a.product_id=p_product_id and a.status='ACTIVE'
      and st.s->>'financialStatus'='PAGANTE' and st.s->>'clevelPatientAliasId'=a.id::text;
$$;
revoke all on function private.eva_clevel_courtesy_pa_entitlement_ids(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Migration-only exact-fragment patching (fails closed on an unexpected deployed body).
create function private.eva_clevel_patient_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clevel_patient_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clevel_patient_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clevel_patient_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clevel_patient_patch('private.eva_clinic_received_pa_entitlement_ids(uuid,uuid,uuid)',
 $old$select trial.id from private.eva_clinic_degustacao_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) trial(id);$old$,
 $new$select trial.id from private.eva_clinic_degustacao_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) trial(id)
  union all
  select clevel.id from private.eva_clevel_courtesy_pa_entitlement_ids(p_empresa_id,p_product_id,p_beneficiary_client_id) clevel(id);$new$);

-- Patient eligibility and tenant scope: an ACTIVE alias in its own portal device session (or
-- the BFF). The portal reconciles the client like for any patient when there is no link yet.
select private.eva_clevel_patient_patch('private.eva_patient_auth_eligible(uuid)',
 $old$exists(select 1 from auth.users u$old$,
 $new$exists(select 1 from private.eva_clevel_patient_scope(p_user_id)) or exists(select 1 from auth.users u$new$);
select private.eva_clevel_patient_patch('private.eva_patient_plan_actor(uuid)',
 $old$else p_user is not null and exists($old$,
 $new$else exists(select 1 from private.eva_clevel_patient_scope(p_user)) or p_user is not null and exists($new$);
select private.eva_clevel_patient_patch('private.eva_patient_auth_scoped(uuid,uuid)',
 $old$exists(select 1 from public.eva_clinic_product_config c$old$,
 $new$exists(select 1 from private.eva_clevel_patient_scope(p_user,p_empresa)) or exists(select 1 from public.eva_clinic_product_config c$new$);

-- The patient gate never touches the staff session of an alias user and denies a code
-- session that is not a portal device; the device session keeps the full proof check.
select private.eva_clevel_patient_patch('private.eva_patient_auth_session_allowed()',
 $old$if v_user is null then return true; end if;$old$,
 $new$if v_user is null then return true; end if;
  if private.eva_clevel_patient_jwt_kind(v_user)='STAFF' then return true; end if;
  if private.eva_clevel_patient_jwt_kind(v_user)='OTHER' then return false; end if;$new$);

-- In the patient session the same user has no staff authority (membership, C-Level owner,
-- and through them every capability, single-owner and context check).
select private.eva_clevel_patient_patch('private.eva_is_member(uuid,uuid)',
 $old$select p_user_id is not null and exists ($old$,
 $new$select p_user_id is not null and private.eva_clevel_patient_staff_authority(p_user_id) and exists ($new$);
select private.eva_clevel_patient_patch('private.eva_is_c_level_owner(uuid)',
 $old$select p_user_id is not null$old$,
 $new$select p_user_id is not null and private.eva_clevel_patient_staff_authority(p_user_id)$new$);

drop function private.eva_clevel_patient_patch(regprocedure,text,text);

-- The number on record a first-access code goes to (normalized 55+DDD+9 digits): the
-- confirmed Auth number; else the typed number when it is one of the record (Auth or
-- identity); else the identity number, then the Auth one. A typed number that is not on
-- record never receives a code.
create function private.eva_patient_first_access_target(p_user uuid,p_typed text)
returns text language sql stable security definer set search_path='' as $$
  select case
    when u.phone_confirmed_at is not null then private.eva_patient_principal_phone(u.phone)
    when private.eva_patient_principal_phone(p_typed) is not null
      and private.eva_patient_principal_phone(p_typed) in (private.eva_patient_principal_phone(i.phone),private.eva_patient_principal_phone(u.phone))
      then private.eva_patient_principal_phone(p_typed)
    else coalesce(private.eva_patient_principal_phone(i.phone),private.eva_patient_principal_phone(u.phone)) end
  from auth.users u join public.eva_identity_profiles i on i.user_id=u.id where u.id=p_user;
$$;
revoke all on function private.eva_patient_first_access_target(uuid,text) from public,anon,authenticated,service_role;

-- Which first access an identity takes: STAFF (same-user patient), PATIENT (a patient whose
-- phone was never confirmed) or null (the normal chain decides, unchanged).
create function private.eva_patient_first_access_kind(p_user uuid)
returns text language sql stable security definer set search_path='' as $$
  select case
    when p_user is null or coalesce(private.eva_patient_auth_eligible(p_user),false) then null
    when private.eva_clevel_patient_staff_ok(p_user) then 'STAFF'
    when exists(select 1 from auth.users u join public.eva_identity_profiles i on i.user_id=u.id
        join public.profiles p on p.id=u.id and p.active
        where u.id=p_user and u.phone_confirmed_at is null and u.deleted_at is null and not coalesce(u.is_anonymous,false)
          and (u.banned_until is null or u.banned_until<=now())
          and i.status='active' and i.eva_role='client' and coalesce(private.eva_clinic_valid_cpf(i.cpf_digits),false))
      and exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text='client')
      and not exists(select 1 from public.user_roles r where r.user_id=p_user and r.role::text<>'client')
      and not exists(select 1 from public.crm_empresa_members m where m.user_id=p_user and m.role::text<>'client')
      and not private.eva_patient_principal_classified(p_user)
      and not exists(select 1 from private.eva_patient_principal_bindings b where b.canonical_identity_user_id=p_user)
      and not coalesce(private.eva_patient_auth_legacy_email_pending(p_user),false) then 'PATIENT'
    else null end;
$$;
revoke all on function private.eva_patient_first_access_kind(uuid) from public,anon,authenticated,service_role;

-- A leftover native sign-up user (failed sign-up of the same number) never blocks the account
-- that owns the record: it loses only the phone. Any other holder blocks.
create function private.eva_patient_first_access_release_orphan(p_phone text,p_owner uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare v_other uuid;
begin
  for v_other in select o.id from auth.users o where o.id<>p_owner and private.eva_patient_principal_phone(o.phone)=p_phone loop
    if not (exists(select 1 from auth.users u where u.id=v_other and u.raw_app_meta_data->>'eva_patient_native_registration'='true')
      and not exists(select 1 from public.profiles p where p.id=v_other or p.central_user_id=v_other)
      and not exists(select 1 from public.eva_identity_profiles i where i.user_id=v_other or i.legacy_central_user_id=v_other)
      and not exists(select 1 from public.user_roles r where r.user_id=v_other)
      and not exists(select 1 from public.crm_empresa_members m where m.user_id=v_other)
      and not exists(select 1 from private.eva_patient_auth_accounts acc where acc.user_id=v_other)
      and not exists(select 1 from public.eva_client_auth_links l where l.user_id=v_other)
      and not exists(select 1 from private.eva_patient_principal_bindings b where b.patient_auth_user_id=v_other)) then
      return false;
    end if;
    update auth.users set phone=null,phone_confirmed_at=null,updated_at=now() where id=v_other;
    delete from auth.sessions where user_id=v_other;
  end loop;
  return true;
end; $$;
revoke all on function private.eva_patient_first_access_release_orphan(text,uuid) from public,anon,authenticated,service_role;

-- Request / hook / verify of a first access. Mirrors the native login (same limits, dedicated
-- route, outbox and receipts); completion needs a fresh native OTP session created after the
-- request and the phone GoTrue just confirmed.
create function private.eva_patient_first_access(p_action text,p_payload jsonb,p_user uuid,p_kind text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare f private.eva_patient_first_access; n private.eva_patient_auth_challenges; acc private.eva_patient_auth_accounts;
  a private.eva_clevel_patient_aliases; v_identity public.eva_identity_profiles;
  v_hash text:=p_payload->>'token_hash'; v_browser text:=p_payload->>'browser_hash';
  v_phone text; v_typed text; v_route record; v_outbox uuid; v_lease uuid; v_session uuid; v_now timestamptz;
  v_link public.eva_client_auth_links; v_link_created boolean:=false; v_lead uuid; v_leads integer; v_product uuid; v_command uuid;
  v_cpf_hash text;
begin
  if coalesce(auth.jwt()->>'role','') is distinct from 'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;
  if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
  select * into v_identity from public.eva_identity_profiles where user_id=p_user;

  if p_action='request' then
    if coalesce(v_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(v_browser,'') !~ '^[0-9a-f]{64}$'
      or coalesce(p_payload->>'identifier_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'ip_hash','') !~ '^[0-9a-f]{64}$' then
      return '{}'::jsonb; end if;
    v_typed:=private.eva_patient_principal_phone(p_payload->>'typed_phone');
    v_phone:=private.eva_patient_first_access_target(p_user,p_payload->>'typed_phone');
    -- No mobile on record: nothing is sent (the portal keeps its neutral support answer).
    if v_phone is null or v_phone !~ '^55[1-9]{2}9[0-9]{8}$' then return jsonb_build_object('state','no_phone'); end if;
    if exists(select 1 from public.eva_identity_profiles o where o.user_id<>p_user and private.eva_patient_principal_phone(o.phone)=v_phone) then
      return '{}'::jsonb; end if;
    if (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour'
        and (c.identifier_hash=p_payload->>'identifier_hash' or c.user_id=p_user))>=3
      or (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour' and c.browser_hash=v_browser)>=5
      or (select count(*) from private.eva_patient_auth_challenges c where c.created_at>now()-interval '1 hour' and c.ip_hash=p_payload->>'ip_hash')>=20
      or exists(select 1 from private.eva_patient_auth_challenges c where c.user_id=p_user and c.created_at>now()-interval '60 seconds') then
      return '{}'::jsonb; end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where private.eva_chip_router_otp_route_pinned(cfg.empresa_id,cfg.metadata->>'patientRegistrationDeviceId',r.device_id)
        and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    if v_route.device_id is null then return '{}'::jsonb; end if;
    select cfg.product_id into v_product from public.eva_clinic_product_config cfg
      join public.eva_products p on p.id=cfg.product_id and p.code='MOBIMEDICAL' and p.status='active'
      where cfg.empresa_id=v_route.empresa_id and cfg.provider_key='MOBIMEDICAL' limit 1;
    if v_product is null or (p_kind='PATIENT' and not private.eva_patient_auth_scoped(p_user,v_route.empresa_id)) then
      return '{}'::jsonb; end if;
    perform 1 from auth.users where id=p_user for update;
    if not private.eva_patient_first_access_release_orphan(v_phone,p_user) then return '{}'::jsonb; end if;
    -- Auth sends the WhatsApp code only to a phone it knows. It stays UNCONFIRMED: only the
    -- native verifyOtp of this code confirms it.
    update auth.users set phone=v_phone,updated_at=now() where id=p_user and phone_confirmed_at is null
      and private.eva_patient_principal_phone(phone) is distinct from v_phone;
    if p_kind='STAFF' then
      select * into a from private.eva_clevel_patient_aliases where user_id=p_user and status<>'REVOKED' for update;
      if a.id is not null and (a.status<>'PENDING' or a.empresa_id<>v_route.empresa_id) then return '{}'::jsonb; end if;
      if a.id is null then
        a.id:=gen_random_uuid();
        v_command:=private.eva_clevel_patient_command(v_route.empresa_id,v_product,a.id,'request',null,jsonb_build_object('status','PENDING'));
        insert into private.eva_clevel_patient_aliases(id,user_id,empresa_id,product_id,status,decision_command_id)
          values(a.id,p_user,v_route.empresa_id,v_product,'PENDING',v_command) returning * into a;
      end if;
    end if;
    insert into private.eva_patient_auth_challenges(token_hash,user_id,empresa_id,identifier_hash,browser_hash,ip_hash)
      values(v_hash,p_user,v_route.empresa_id,p_payload->>'identifier_hash',v_browser,p_payload->>'ip_hash');
    insert into private.eva_patient_first_access(token_hash,user_id,empresa_id,kind,phone,alias_id)
      values(v_hash,p_user,v_route.empresa_id,p_kind,v_phone,a.id);
    return jsonb_build_object('phone','+'||v_phone,'phone_tail',right(v_phone,2),
      'typed_matches',v_typed is not null and v_typed=v_phone);
  end if;

  if p_action='hook_claim' then
    select x.* into f from private.eva_patient_first_access x join private.eva_patient_auth_challenges c on c.token_hash=x.token_hash
      where x.user_id=p_user and x.completed_at is null and c.status='REQUESTED' and c.created_at>now()-interval '30 seconds'
      order by c.created_at desc limit 1;
    if f.token_hash is null or coalesce(p_payload->>'hook_id_hash','') !~ '^[0-9a-f]{64}$'
      or exists(select 1 from private.eva_patient_auth_hook_receipts where hook_id_hash=p_payload->>'hook_id_hash')
      or regexp_replace(coalesce(p_payload->>'phone',''),'[^0-9]','','g')<>f.phone
      or not exists(select 1 from auth.users u where u.id=p_user and private.eva_patient_principal_phone(u.phone)=f.phone) then
      return '{}'::jsonb; end if;
    select r.* into v_route from private.eva_patient_self_registration_active_route() r
      join public.eva_clinic_product_config cfg on cfg.empresa_id=r.empresa_id and cfg.provider_key='MOBIMEDICAL'
      where r.empresa_id=f.empresa_id
        and private.eva_chip_router_otp_route_pinned(cfg.empresa_id,cfg.metadata->>'patientRegistrationDeviceId',r.device_id)
        and cfg.metadata->>'patientRegistrationAgentId'=r.agent_id::text;
    if v_route.device_id is null then return '{}'::jsonb; end if;
    perform 1 from private.eva_patient_auth_challenges where token_hash=f.token_hash for update;
    insert into public.message_delivery_outbox(conversation_id,device_id,source,idempotency_key,content,status,attempt_count,last_attempt_at)
      values(null,v_route.device_id,'clinic_first_access_otp','patient-first-access:'||f.token_hash,
        'Código de acesso ao Portal MobiMedical','sending',1,now()) returning id into v_outbox;
    insert into private.eva_patient_auth_hook_receipts(hook_id_hash,challenge_hash,outbox_id)
      values(p_payload->>'hook_id_hash',f.token_hash,v_outbox);
    update private.eva_patient_auth_challenges set status='SENDING' where token_hash=f.token_hash;
    return jsonb_build_object('device_id',v_route.device_id,'instance_name',v_route.instance_name,'api_url',v_route.api_url,'outbox_id',v_outbox);
  end if;

  select * into f from private.eva_patient_first_access where token_hash=v_hash and user_id=p_user and completed_at is null;
  select * into n from private.eva_patient_auth_challenges where token_hash=v_hash for update;
  if f.token_hash is null or n.token_hash is null or n.user_id is distinct from p_user or n.delivery_channel<>'WHATSAPP'
    or n.expires_at<=now() or n.browser_hash is distinct from v_browser then return '{}'::jsonb; end if;
  if p_action='request_fail' then
    if n.status='REQUESTED' then update private.eva_patient_auth_challenges set status='FAILED' where token_hash=v_hash; end if;
    return '{}'::jsonb;
  end if;
  if p_action='verify_reserve' then
    -- An unknown delivery is retryable only for this exact receipt; it is never proof.
    if n.status not in ('SENT','VERIFYING') and not (n.status='FAILED' and exists(
        select 1 from private.eva_patient_auth_hook_receipts h join public.message_delivery_outbox o on o.id=h.outbox_id
        where h.challenge_hash=v_hash and o.idempotency_key='patient-first-access:'||v_hash and o.status='delivery_unknown')) then
      return '{}'::jsonb; end if;
    if n.attempts>=5 or (n.status='VERIFYING' and n.verify_lease_until>now()) then return '{}'::jsonb; end if;
    v_lease:=gen_random_uuid();
    update private.eva_patient_auth_challenges set status='VERIFYING',attempts=attempts+1,verify_lease=v_lease,
      verify_lease_until=now()+interval '30 seconds' where token_hash=v_hash;
    return jsonb_build_object('phone','+'||f.phone,'user_id',p_user,'lease',v_lease);
  end if;
  if n.status<>'VERIFYING' or n.verify_lease::text is distinct from p_payload->>'lease' or n.verify_lease_until<=now() then
    return '{}'::jsonb; end if;
  if p_action='verify_fail' then
    update private.eva_patient_auth_challenges set status='SENT',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
    return '{}'::jsonb;
  end if;
  if p_action<>'verify_complete' then return '{}'::jsonb; end if;
  v_session:=case when coalesce(p_payload->>'native_session_id','') ~ '^[0-9a-f-]{36}$' then (p_payload->>'native_session_id')::uuid end;
  if v_session is null or p_payload->>'user_id' is distinct from p_user::text
    or not coalesce(private.eva_clinic_valid_cpf(p_payload->>'cpf_digits'),false)
    or v_identity.cpf_digits is distinct from p_payload->>'cpf_digits'
    -- GoTrue verifyOtp of this code confirmed the phone; nothing else may.
    or not exists(select 1 from auth.users u where u.id=p_user and u.phone_confirmed_at is not null
      and u.phone_confirmed_at>=n.created_at and private.eva_patient_principal_phone(u.phone)=f.phone)
    or not exists(select 1 from auth.sessions s join auth.mfa_amr_claims amr on amr.session_id=s.id
      where s.id=v_session and s.user_id=p_user and s.created_at>=n.created_at
        and (s.not_after is null or s.not_after>now()) and amr.authentication_method='otp' and amr.created_at>=n.created_at)
    or exists(select 1 from private.eva_patient_auth_devices x where x.native_session_id=v_session)
    or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
    or exists(select 1 from private.eva_patient_auth_devices x where x.token_hash=p_payload->>'device_hash')
    or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000
    or exists(select 1 from public.eva_identity_profiles o where o.user_id<>p_user and private.eva_patient_principal_phone(o.phone)=f.phone)
    or (f.kind='STAFF' and not private.eva_clevel_patient_staff_ok(p_user)) then
    return '{}'::jsonb; end if;
  v_now:=clock_timestamp();
  -- The confirmed number becomes the one of the identity.
  update public.eva_identity_profiles set phone=f.phone,updated_at=now() where user_id=p_user
    and regexp_replace(coalesce(phone,''),'[^0-9]','','g') is distinct from f.phone;

  if f.kind='STAFF' then
    select * into a from private.eva_clevel_patient_aliases where id=f.alias_id for update;
    if a.id is null or a.status<>'PENDING' or a.user_id<>p_user then return '{}'::jsonb; end if;
    -- The client: the existing link, or the single lead of this phone with this CPF everywhere.
    select * into v_link from public.eva_client_auth_links where user_id=p_user and empresa_id=a.empresa_id for update;
    if v_link.id is not null and v_link.status='SUSPENDED' then return '{}'::jsonb; end if;
    if v_link.id is not null and v_link.status='REVOKED' then
      update public.eva_client_auth_links set status='ACTIVE',updated_at=now() where id=v_link.id;
      v_link_created:=true;
    elsif v_link.id is null then
      v_cpf_hash:=encode(sha256(convert_to(v_identity.cpf_digits,'UTF8')),'hex');
      select count(*),(array_agg(l.id order by l.id))[1] into v_leads,v_lead from public.crm_leads l
        where l.empresa_id=a.empresa_id and l.lifecycle_status<>'archived'
          and (l.routed_product_id is null or l.routed_product_id=a.product_id)
          and private.eva_patient_principal_phone(l.contact_number)=f.phone;
      if v_leads=1
        and not exists(select 1 from public.eva_client_auth_links x where x.empresa_id=a.empresa_id and x.client_id=v_lead)
        and not exists(select 1 from public.eva_client_relationships r where r.beneficiary_client_id=v_lead
          and r.responsible_client_id<>v_lead and r.status='ACTIVE' and r.relationship_type in ('DEPENDENT','BENEFICIARY','GUARDIAN'))
        and not exists(select 1 from public.eva_clinic_provider_bindings b where b.empresa_id=a.empresa_id and b.client_id=v_lead
          and (b.provider_key<>'MOBIMEDICAL' or b.product_id<>a.product_id or b.provider_client_ref_hash is distinct from v_cpf_hash))
        and not exists(select 1 from public.eva_finance_customers c where c.empresa_id=a.empresa_id and c.source_lead_id=v_lead
          and (c.person_kind<>'person' or regexp_replace(coalesce(c.document,''),'[^0-9]','','g') is distinct from v_identity.cpf_digits))
        and not exists(select 1 from private.eva_clinic_degustacoes d where d.empresa_id=a.empresa_id and d.client_id=v_lead and d.status='CONCEDIDA') then
        insert into public.eva_client_auth_links(empresa_id,client_id,user_id,status,created_by)
          values(a.empresa_id,v_lead,p_user,'ACTIVE',p_user);
        v_link_created:=true;
      end if;
    end if;
    update private.eva_clevel_patient_aliases set status='ACTIVE',native_session_id=v_session,phone_verified_at=v_now,
      activated_at=v_now,activation_challenge=v_hash,link_created=link_created or v_link_created where id=a.id returning * into a;
  end if;

  insert into private.eva_patient_auth_accounts(user_id,empresa_id) values(p_user,f.empresa_id)
    on conflict(user_id) do update set failed_pin_attempts=0 returning * into acc;
  if acc.empresa_id is distinct from f.empresa_id then raise exception 'patient_first_access_failed'; end if;
  -- The person creates a new PIN after this code.
  update private.eva_patient_auth_accounts set pin_hash=null,pin_change_lease=null,pin_change_lease_at=null where user_id=p_user;
  update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,unlocked_until=now(),version=version+1
    where token_hash=p_payload->>'previous_device_hash' and user_id=p_user and revoked_at is null;
  insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext)
    values(p_payload->>'device_hash',p_user,v_session,p_payload->>'proof_hash',p_payload->>'ciphertext');
  update private.eva_patient_auth_challenges set status='CONSUMED',verify_lease=null,verify_lease_until=null where token_hash=v_hash;
  update private.eva_patient_first_access set completed_at=v_now where token_hash=v_hash;
  if not coalesce(private.eva_patient_auth_eligible(p_user),false) or not private.eva_patient_auth_scoped(p_user,f.empresa_id) then
    raise exception 'patient_first_access_failed'; end if;
  if f.kind='STAFF' then
    perform private.eva_clevel_courtesy_sync(p_user);
    perform private.eva_clevel_patient_command(a.empresa_id,a.product_id,a.id,'activate',p_user,
      jsonb_build_object('status','ACTIVE','nativeSessionId',v_session,'linkCreated',v_link_created));
  end if;
  if coalesce(p_payload->>'pin_identifier_hash','') ~ '^[0-9a-f]{64}$' then
    insert into private.eva_patient_auth_pin_attempts(identifier_hash,ip_hash,browser_hash,user_id,outcome)
      values(p_payload->>'pin_identifier_hash',repeat('0',64),v_browser,p_user,'RESET');
  end if;
  perform private.eva_patient_auth_record(p_user,f.empresa_id,'otp_verified',v_session,1);
  return jsonb_build_object('completed',true,'unlocked_until',now()+interval '15 minutes','pin_configured',false);
end; $$;
revoke all on function private.eva_patient_first_access(text,jsonb,uuid,text) from public,anon,authenticated,service_role;

-- New outermost BFF command. Only first-access identities and alias users take the branches
-- below; everyone else goes to the unchanged chain.
alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_clevel_alias;
revoke all on function private.eva_patient_auth_command_pre_clevel_alias(text,jsonb) from public,anon,authenticated,service_role;
create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_hash text:=p_payload->>'token_hash';
  v_identifier text:=regexp_replace(coalesce(p_payload->>'identifier',''),'[^0-9]','','g');
  v_user uuid; v_kind text; v_result jsonb; v_email text; v_session uuid; v_had_pin boolean; v_notice_id uuid; v_new_device boolean;
  v_target text; v_typed text; f private.eva_patient_first_access;
  acc private.eva_patient_auth_accounts; d private.eva_patient_auth_devices; lg private.eva_patient_auth_pin_logins;
begin
  if coalesce(auth.jwt()->>'role','') is distinct from 'service_role' then raise exception 'patient_auth_denied' using errcode='42501'; end if;

  -- 1. An existing CPF that the normal login does not take: first access by the record number.
  if p_action='request' and v_identifier ~ '^[0-9]{11}$' and coalesce(private.eva_clinic_valid_cpf(v_identifier),false) then
    select i.user_id into v_user from public.eva_identity_profiles i where i.cpf_digits=v_identifier and i.status='active'
      and (select count(*) from public.eva_identity_profiles x where x.cpf_digits=v_identifier)=1;
    v_kind:=private.eva_patient_first_access_kind(v_user);
    if v_kind is not null then return private.eva_patient_first_access(p_action,p_payload,v_user,v_kind); end if;
    v_result:=private.eva_patient_auth_command_pre_clevel_alias(p_action,p_payload);
    -- The normal login sends to the Auth number; sign-up learns only whether it is the typed one.
    v_typed:=private.eva_patient_principal_phone(p_payload->>'typed_phone');
    if v_user is not null and v_typed is not null and v_result ? 'phone' then
      v_target:=private.eva_patient_principal_phone(v_result->>'phone');
      v_result:=v_result||jsonb_build_object('phone_tail',right(v_target,2),'typed_matches',v_target=v_typed);
    end if;
    return v_result;
  end if;
  if p_action='hook_claim' and coalesce(p_payload->>'user_id','') ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    select x.* into f from private.eva_patient_first_access x join private.eva_patient_auth_challenges c on c.token_hash=x.token_hash
      where x.user_id=(p_payload->>'user_id')::uuid and x.completed_at is null and c.status='REQUESTED'
        and c.created_at>now()-interval '30 seconds'
      order by c.created_at desc limit 1;
    if f.token_hash is not null then return private.eva_patient_first_access(p_action,p_payload,f.user_id,f.kind); end if;
  elsif p_action in ('request_fail','verify_reserve','verify_fail','verify_complete') and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$' then
    select * into f from private.eva_patient_first_access where token_hash=v_hash and completed_at is null;
    if f.token_hash is not null then return private.eva_patient_first_access(p_action,p_payload,f.user_id,f.kind); end if;
  end if;

  -- 2. Account PIN of an alias user: the Auth password belongs to the staff login and is
  -- never rotated. The PIN is set on the current portal device session.
  if p_action in ('account_pin_prepare','account_pin_set') and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$' then
    select x.user_id into v_user from private.eva_patient_auth_devices x where x.token_hash=v_hash;
    if v_user is not null and exists(select 1 from private.eva_clevel_patient_aliases a where a.user_id=v_user) then
      if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then return '{}'::jsonb; end if;
      if p_action='account_pin_prepare' then
        v_result:=private.eva_patient_auth_command_pre_clevel_alias(p_action,p_payload);
        if v_result ? 'lease' then return v_result||jsonb_build_object('credential_mode','current_session'); end if;
        return v_result;
      end if;
      select * into acc from private.eva_patient_auth_accounts where user_id=v_user for update;
      select * into d from private.eva_patient_auth_devices where token_hash=v_hash for update;
      if d.token_hash is null or d.revoked_at is not null or d.expires_at<=now() or d.unlocked_until<=now()
        or d.otp_verified_at<=now()-interval '10 minutes'
        or not private.eva_patient_auth_eligible(v_user) or not private.eva_patient_auth_scoped(v_user,acc.empresa_id)
        or acc.pin_change_lease is null or acc.pin_change_lease::text is distinct from p_payload->>'lease'
        or acc.pin_change_lease_at<=clock_timestamp()-interval '60 seconds'
        or coalesce(p_payload->>'pin_secret','') !~ '^[0-9a-f]{64}$'
        or p_payload->>'native_session_id' is distinct from d.native_session_id::text
        or not exists(select 1 from auth.sessions s where s.id=d.native_session_id and s.user_id=v_user
          and (s.not_after is null or s.not_after>now())) then
        return '{}'::jsonb; end if;
      v_had_pin:=acc.pin_hash is not null;
      update private.eva_patient_auth_accounts set pin_hash=extensions.crypt(p_payload->>'pin_secret',extensions.gen_salt('bf',10)),
        pin_set_at=clock_timestamp(),pin_version=pin_version+1,pin_change_lease=null,pin_change_lease_at=null,failed_pin_attempts=0
        where user_id=v_user returning * into acc;
      -- Other portal devices of this person stop; their patient sessions end. Staff sessions stay.
      delete from auth.sessions s where s.user_id=v_user and s.id<>d.native_session_id
        and exists(select 1 from private.eva_patient_auth_devices x where x.user_id=v_user and x.native_session_id=s.id);
      update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,pin_hash=null,unlocked_until=now(),version=version+1
        where user_id=v_user and token_hash<>d.token_hash and revoked_at is null;
      update private.eva_patient_auth_devices set pin_hash=null,otp_verified_at='epoch'::timestamptz,failed_pin_attempts=0,
        unlocked_until=now()+interval '15 minutes',refresh_lease=null,refresh_lease_until=null,version=version+1
        where token_hash=d.token_hash;
      perform private.eva_patient_auth_record(v_user,acc.empresa_id,case when v_had_pin then 'account_pin_reset' else 'account_pin_set' end,
        v_user,acc.pin_version);
      if v_had_pin then v_notice_id:=private.eva_patient_auth_queue_notice(v_user,acc.empresa_id,'PIN_RESET'); end if;
      return jsonb_build_object('completed',true,'reset',v_had_pin,'unlocked_until',now()+interval '15 minutes')
        ||case when v_notice_id is null then '{}'::jsonb else jsonb_build_object('notice_id',v_notice_id) end;
    end if;
  end if;

  -- 3. CPF + PIN of an alias user from another browser: the session comes from a one-time
  -- sign-in token of the confirmed staff e-mail (nothing is sent), never from the password.
  if p_action='pin_login' then
    v_result:=private.eva_patient_auth_command_pre_clevel_alias(p_action,p_payload);
    if v_result->>'mode'='session' and coalesce(v_result->>'user_id','') ~ '^[0-9a-f-]{36}$'
      and exists(select 1 from private.eva_clevel_patient_aliases a where a.user_id=(v_result->>'user_id')::uuid) then
      select u.email into v_email from auth.users u where u.id=(v_result->>'user_id')::uuid and u.email_confirmed_at is not null
        and coalesce(u.email,'') ~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$';
      if v_email is null then
        update private.eva_patient_auth_pin_logins set status='ABORTED' where id::text=v_result->>'login_id' and status='RESERVED';
        return '{}'::jsonb;
      end if;
      return (v_result-'credential_version')||jsonb_build_object('credential_mode','email_link','email',v_email);
    end if;
    return v_result;
  end if;
  if p_action='pin_login_complete' and coalesce(p_payload->>'login_id','') ~ '^[0-9a-f-]{36}$' then
    select * into lg from private.eva_patient_auth_pin_logins where id=(p_payload->>'login_id')::uuid for update;
    if lg.id is not null and exists(select 1 from private.eva_clevel_patient_aliases a where a.user_id=lg.user_id) then
      if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null)
        or lg.status<>'RESERVED' or lg.lease::text is distinct from p_payload->>'lease'
        or lg.browser_hash is distinct from p_payload->>'browser_hash' then return '{}'::jsonb; end if;
      select * into acc from private.eva_patient_auth_accounts where user_id=lg.user_id for update;
      v_session:=case when coalesce(p_payload->>'native_session_id','') ~ '^[0-9a-f-]{36}$' then (p_payload->>'native_session_id')::uuid end;
      if v_session is null or lg.expires_at<=clock_timestamp() or acc.pin_hash is null
        or not private.eva_patient_auth_eligible(lg.user_id) or not private.eva_patient_auth_scoped(lg.user_id,acc.empresa_id)
        or not exists(select 1 from auth.sessions s join auth.mfa_amr_claims amr on amr.session_id=s.id
          where s.id=v_session and s.user_id=lg.user_id and s.created_at>=lg.created_at-interval '5 seconds'
            and (s.not_after is null or s.not_after>now()) and amr.authentication_method in ('magiclink','otp')
            and amr.created_at>=lg.created_at-interval '5 seconds')
        or exists(select 1 from private.eva_patient_auth_devices x where x.native_session_id=v_session)
        or coalesce(p_payload->>'device_hash','') !~ '^[0-9a-f]{64}$' or coalesce(p_payload->>'proof_hash','') !~ '^[0-9a-f]{64}$'
        or coalesce(p_payload->>'ciphertext','') not like 'v1.%' or length(p_payload->>'ciphertext')>12000
        or exists(select 1 from private.eva_patient_auth_devices x where x.token_hash=p_payload->>'device_hash') then
        update private.eva_patient_auth_pin_logins set status='ABORTED' where id=lg.id;
        return '{}'::jsonb;
      end if;
      update private.eva_patient_auth_devices set revoked_at=now(),ciphertext=null,unlocked_until=now(),version=version+1
        where token_hash=p_payload->>'previous_device_hash' and user_id=lg.user_id and revoked_at is null;
      -- Not OTP-proven: this device may not set or reset the PIN by itself.
      insert into private.eva_patient_auth_devices(token_hash,user_id,native_session_id,proof_hash,ciphertext,otp_verified_at)
        values(p_payload->>'device_hash',lg.user_id,v_session,p_payload->>'proof_hash',p_payload->>'ciphertext','epoch'::timestamptz);
      v_new_device:=not exists(select 1 from private.eva_patient_auth_challenges c where c.user_id=lg.user_id
          and c.browser_hash=lg.browser_hash and c.status='CONSUMED')
        and not exists(select 1 from private.eva_patient_auth_pin_logins x where x.user_id=lg.user_id
          and x.browser_hash=lg.browser_hash and x.status='COMPLETED');
      update private.eva_patient_auth_pin_logins set status='COMPLETED',native_session_id=v_session,new_device=v_new_device where id=lg.id;
      perform private.eva_patient_auth_record(lg.user_id,acc.empresa_id,'pin_login',lg.id,1);
      if v_new_device then v_notice_id:=private.eva_patient_auth_queue_notice(lg.user_id,acc.empresa_id,'NEW_DEVICE_LOGIN'); end if;
      return jsonb_build_object('completed',true,'unlocked_until',now()+interval '15 minutes','new_device',v_new_device)
        ||case when v_notice_id is null then '{}'::jsonb else jsonb_build_object('notice_id',v_notice_id) end;
    end if;
  end if;

  return private.eva_patient_auth_command_pre_clevel_alias(p_action,p_payload);
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;
-- public.eva_patient_auth_command (20261025120100, chip of the conversation) is unchanged and
-- keeps calling private.eva_patient_auth_command by name, now this function.

notify pgrst,'reload schema';
commit;
