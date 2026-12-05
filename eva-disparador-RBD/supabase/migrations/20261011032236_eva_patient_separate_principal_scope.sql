-- Purpose-specific adapters. No alias is added to the global identity resolver.
-- All legacy permissions and independent clinical/financial gates are retained.
begin;

create function private.eva_patient_identity_cpf(p_user uuid)
returns text language sql stable security definer set search_path='' as $$
 select case when private.eva_patient_principal_classified(p_user)
 then (select s.cpf_digits from private.eva_patient_principal_scope(p_user) s)
 else (select i.cpf_digits from public.eva_identity_profiles i where i.user_id=p_user and i.status='active') end;
$$;
revoke all on function private.eva_patient_identity_cpf(uuid) from public,anon,authenticated,service_role;

-- This composite is transient and private: the patient profile is never updated.
create function private.eva_patient_identity_for_scope(p_user uuid)
returns public.eva_identity_profiles language plpgsql stable security definer set search_path='' as $$
declare i public.eva_identity_profiles;
begin
 select * into i from public.eva_identity_profiles where user_id=p_user;
 if private.eva_patient_principal_classified(p_user) then
  if not exists(select 1 from private.eva_patient_principal_scope(p_user)) then
   raise exception 'patient_scope_denied' using errcode='42501'; end if;
  i.cpf_digits:=private.eva_patient_identity_cpf(p_user);
 end if;
 return i;
end; $$;
revoke all on function private.eva_patient_identity_for_scope(uuid) from public,anon,authenticated,service_role;

create function private.eva_patient_scope_client_owned(p_user uuid,p_empresa uuid,p_client uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select case when private.eva_patient_principal_classified(p_user)
 then exists(select 1 from private.eva_patient_principal_scope(p_user,p_empresa) s where s.client_id=p_client)
 else exists(select 1 from public.eva_client_auth_links l where l.user_id=p_user
   and l.empresa_id=p_empresa and l.client_id=p_client and l.status='ACTIVE') end;
$$;
revoke all on function private.eva_patient_scope_client_owned(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Mutating consumers hold the binding until transaction end. Revocation takes
-- an exclusive row lock, so no mutation can authorize from a stale ACTIVE read
-- while revocation commits concurrently.
create function private.eva_patient_principal_mutation_allowed(p_user uuid)
returns boolean language plpgsql security definer set search_path='' as $$
begin
 if not private.eva_patient_principal_classified(p_user) then return true; end if;
 perform 1 from private.eva_patient_principal_bindings b
  where b.patient_auth_user_id=p_user and b.status='ACTIVE' for share;
 if not found then return false; end if;
 return exists(select 1 from private.eva_patient_principal_scope(p_user));
end; $$;
revoke all on function private.eva_patient_principal_mutation_allowed(uuid) from public,anon,authenticated,service_role;

-- Migration-only exact-fragment patching preserves OID, owner, grants and all
-- function security attributes. Unexpected deployed definitions fail closed.
create function private.eva_patient_scope_patch(p_target regprocedure,p_old text,p_new text,p_old_second text default null,p_new_second text default null)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'patient_scope_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 if p_old_second is not null then
  if length(p_old_second)=0 or p_new_second is null
   or (length(d)-length(replace(d,p_old_second,'')))/length(p_old_second)<>1 then
   raise exception 'patient_scope_definition_mismatch: %',p_target; end if;
  d:=replace(d,p_old_second,p_new_second);
 end if;
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'patient_scope_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_patient_scope_patch(regprocedure,text,text,text,text) from public,anon,authenticated,service_role;

select private.eva_patient_scope_patch('private.eva_patient_auth_eligible(uuid)',
 $old$select exists(select 1 from auth.users u$old$,
 $new$select case when private.eva_patient_principal_classified(p_user_id) then
 exists(select 1 from private.eva_patient_principal_scope(p_user_id)) else
 exists(select 1 from auth.users u$new$,
 $old$l.status='ACTIVE')));$old$,$new$l.status='ACTIVE'))) end;$new$);
select private.eva_patient_scope_patch('private.eva_patient_auth_scoped(uuid,uuid)',
 $old$select exists(select 1 from public.eva_clinic_product_config c$old$,
 $new$select case when private.eva_patient_principal_classified(p_user) then
 exists(select 1 from private.eva_patient_principal_scope(p_user,p_empresa)) else
 exists(select 1 from public.eva_clinic_product_config c$new$,
 $old$r.empresa_id=p_empresa)));$old$,$new$r.empresa_id=p_empresa))) end;$new$);
select private.eva_patient_scope_patch('private.eva_patient_plan_actor(uuid)',
 $old$select p_user is not null and exists($old$,
 $new$select case when private.eva_patient_principal_classified(p_user) then
 exists(select 1 from private.eva_patient_principal_scope(p_user)) else p_user is not null and exists($new$,
 $old$ur.role<>'client'::public.app_role));$old$,$new$ur.role<>'client'::public.app_role)) end;$new$);

select private.eva_patient_scope_patch('private.eva_patient_auth_session_allowed()',
 $old$if v_user is null then return true; end if;$old$,
 $new$if v_user is null then return true; end if;
  if private.eva_patient_principal_classified(v_user) and (
    not exists(select 1 from private.eva_patient_principal_scope(v_user))
    or not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=v_user)
  ) then return false; end if;$new$);

create or replace function private.eva_patient_auth_resolve_identifier(p_identifier text)
returns uuid language sql stable security invoker set search_path='' as $$
 with candidates as (
  select case when exists(select 1 from private.eva_patient_principal_bindings b
    where b.canonical_identity_user_id=i.user_id)
   then (select b.patient_auth_user_id from private.eva_patient_principal_bindings b
    cross join lateral private.eva_patient_principal_scope(b.patient_auth_user_id) s
    where b.canonical_identity_user_id=i.user_id and s.canonical_identity_user_id=i.user_id)
   else i.user_id end as user_id
  from public.eva_identity_profiles i
  where p_identifier ~ '^[0-9]{11}$' and private.eva_clinic_valid_cpf(p_identifier) and i.cpf_digits=p_identifier
  union
  select u.id from auth.users u where p_identifier ~ '^[0-9]{10,15}$'
   and u.phone_confirmed_at is not null
   and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g') in
    (p_identifier,case when p_identifier ~ '^[0-9]{10,11}$' then '55'||p_identifier else p_identifier end)
   and (not private.eva_patient_principal_classified(u.id)
    or exists(select 1 from private.eva_patient_principal_scope(u.id)))
 ) select case when count(*)=1 then min(user_id::text)::uuid end from candidates where user_id is not null;
$$;

select private.eva_patient_scope_patch('private.eva_patient_auth_command_pre_verified_identity(text,jsonb)',
 $old$exists(select 1 from public.eva_identity_profiles identity
        where identity.user_id=v_user and identity.cpf_digits=p_payload->>'cpf_digits' for share)$old$,
 $new$coalesce(private.eva_patient_identity_cpf(v_user)=p_payload->>'cpf_digits',false)$new$);
select private.eva_patient_scope_patch('private.eva_patient_auth_command_pre_verified_identity(text,jsonb)',
 $old$exists(select 1 from public.eva_identity_profiles identity
        where identity.user_id=v_challenge.user_id and identity.cpf_digits=p_payload->>'cpf_digits' for share)$old$,
 $new$coalesce(private.eva_patient_identity_cpf(v_challenge.user_id)=p_payload->>'cpf_digits',false)$new$);

select private.eva_patient_scope_patch('private.eva_current_client_id(uuid,uuid)',
 $old$select l.client_id
  from public.eva_client_auth_links l
  where l.empresa_id=p_empresa_id and l.user_id=p_user_id and l.status='ACTIVE'
  limit 1;$old$,
 $new$select case when private.eva_patient_principal_classified(p_user_id)
  then (select s.client_id from private.eva_patient_principal_scope(p_user_id,p_empresa_id) s)
  else (select l.client_id from public.eva_client_auth_links l
   where l.empresa_id=p_empresa_id and l.user_id=p_user_id and l.status='ACTIVE' limit 1) end;$new$);
select private.eva_patient_scope_patch('private.eva_clinic_exact_self_actor(uuid,uuid,uuid)',
 $old$exists(
      select 1 from public.eva_client_auth_links l
      where l.empresa_id=p_empresa_id and l.client_id=p_beneficiary_client_id
        and l.user_id=p_actor_user_id and l.status='ACTIVE'
    )$old$,
 $new$private.eva_patient_scope_client_owned(p_actor_user_id,p_empresa_id,p_beneficiary_client_id)$new$);
select private.eva_patient_scope_patch('public.eva_clinic_patient_self_context()',
 $old$begin
  if v_actor is null$old$,
 $new$begin
  if private.eva_patient_principal_classified(auth.uid()) then
   if not private.eva_patient_auth_session_allowed() or not exists(select 1 from private.eva_patient_principal_scope(auth.uid())) then
    raise exception 'Clinical access denied' using errcode='42501'; end if;
   return jsonb_build_object('contexts',(select jsonb_agg(jsonb_build_object('empresaId',s.empresa_id,
    'productId',s.product_id,'beneficiaryClientId',s.client_id)) from private.eva_patient_principal_scope(auth.uid()) s),'externalEffects',false);
  end if;
  if v_actor is null$new$);
select private.eva_patient_scope_patch('private.eva_patient_plan_scope(uuid,boolean)',
 $old$begin
 if not coalesce(private.eva_patient_plan_actor(p_user),false)$old$,
 $new$begin
 if private.eva_patient_principal_classified(p_user) then
  if p_materialize and not private.eva_patient_principal_mutation_allowed(p_user) then
   raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
  if not exists(select 1 from private.eva_patient_principal_scope(p_user)) then
   raise exception 'patient_plan_access_denied' using errcode='42501'; end if;
  return (select jsonb_build_object('empresaId',s.empresa_id,'productId',s.product_id,
   'clientId',s.client_id,'identityRequired',false) from private.eva_patient_principal_scope(p_user) s);
 end if;
 if not coalesce(private.eva_patient_plan_actor(p_user),false)$new$);
select private.eva_patient_scope_patch('public.eva_patient_plan_identity_confirm(text)',
 $old$perform pg_catalog.pg_advisory_xact_lock$old$,
 $new$if private.eva_patient_principal_classified(uid) then
  if private.eva_patient_identity_cpf(uid) is distinct from p_cpf then
   raise exception 'patient_plan_identity_denied' using errcode='42501'; end if;
  return jsonb_build_object('confirmed',true,'externalEffects',false);
 end if;
 perform pg_catalog.pg_advisory_xact_lock$new$);

-- Consumers use a private transient patient record. No canonical identity
-- fields other than CPF are projected, and the executing actor remains real.
select private.eva_patient_scope_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$select * into ip from public.eva_identity_profiles where user_id=uid;$old$,
 $new$ip:=private.eva_patient_identity_for_scope(uid);$new$);
select private.eva_patient_scope_patch('public.eva_patient_clinic_trial_prepare(boolean)',
 $old$select encode(extensions.digest(ip.cpf_digits,'sha256'),'hex') into h from public.eva_identity_profiles ip where ip.user_id=uid;$old$,
 $new$h:=encode(extensions.digest(private.eva_patient_identity_cpf(uid),'sha256'),'hex');$new$);
select private.eva_patient_scope_patch('public.eva_patient_clinic_paid_prepare(boolean)',
 $old$select * into ip from public.eva_identity_profiles where user_id=uid and status='active';$old$,
 $new$ip:=private.eva_patient_identity_for_scope(uid);$new$);
select private.eva_patient_scope_patch('public.eva_patient_plan_checkout_command(uuid,text,jsonb)',
 $old$exists(select 1 from public.eva_client_auth_links al where al.empresa_id=c.empresa_id and al.client_id=c.source_lead_id and al.user_id=p_actor_user_id and al.status='ACTIVE')$old$,
 $new$private.eva_patient_scope_client_owned(p_actor_user_id,c.empresa_id,c.source_lead_id)$new$);
select private.eva_patient_scope_patch('public.eva_patient_plan_checkout_command(uuid,text,jsonb)',
 $old$(select cpf_digits from public.eva_identity_profiles where user_id=p_actor_user_id)$old$,
 $new$private.eva_patient_identity_cpf(p_actor_user_id)$new$);
select private.eva_patient_scope_patch('public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
 $old$exists(select 1 from public.eva_client_auth_links where empresa_id=s.empresa_id and client_id=c.source_lead_id and user_id=p_actor_user_id and status='ACTIVE')$old$,
 $new$private.eva_patient_scope_client_owned(p_actor_user_id,s.empresa_id,c.source_lead_id)$new$);
select private.eva_patient_scope_patch('public.eva_patient_plan_dependent_slot_assign(uuid,integer,text,text)',
 $old$(select cpf_digits from public.eva_identity_profiles where user_id=uid)$old$,
 $new$private.eva_patient_identity_cpf(uid)$new$);

select private.eva_patient_scope_patch('private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)',
 $old$exists(select 1 from public.eva_identity_profiles ip where ip.user_id=p_user and ip.status='active'
  and private.eva_clinic_valid_cpf(ip.cpf_digits) and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=p_cpf_hash)$old$,
 $new$(private.eva_clinic_valid_cpf(private.eva_patient_identity_cpf(p_user))
  and encode(extensions.digest(private.eva_patient_identity_cpf(p_user),'sha256'),'hex')=p_cpf_hash)$new$);
select private.eva_patient_scope_patch('private.eva_clinic_trial_context_ok(uuid,uuid,uuid,uuid,text,uuid,text)',
 $old$(p_client is null or exists(select 1 from public.eva_client_auth_links l join public.crm_leads cl on cl.id=l.client_id and cl.empresa_id=l.empresa_id
  where l.user_id=p_user and l.empresa_id=p_empresa and l.client_id=p_client and l.status='ACTIVE'))$old$,
 $new$((p_client is null and not private.eva_patient_principal_classified(p_user))
  or private.eva_patient_scope_client_owned(p_user,p_empresa,p_client))$new$);
select private.eva_patient_scope_patch('private.eva_clinic_financial_identity_context_ok(private.eva_clinic_financial_syncs)',
 $old$exists(select 1 from public.eva_identity_profiles ip join public.eva_client_auth_links l on l.user_id=ip.user_id
  where ip.user_id=t.actor_user_id and ip.status='active' and private.eva_clinic_valid_cpf(ip.cpf_digits)
   and encode(extensions.digest(ip.cpf_digits,'sha256'),'hex')=t.cpf_sha256
   and l.empresa_id=t.empresa_id and l.client_id=t.client_id and l.status='ACTIVE')$old$,
 $new$(private.eva_patient_scope_client_owned(t.actor_user_id,t.empresa_id,t.client_id)
  and private.eva_clinic_valid_cpf(private.eva_patient_identity_cpf(t.actor_user_id))
  and encode(extensions.digest(private.eva_patient_identity_cpf(t.actor_user_id),'sha256'),'hex')=t.cpf_sha256)$new$);

-- Additional adapters below are part of the same atomic migration.
select private.eva_patient_scope_patch('public.eva_clinic_patient_readiness(uuid,uuid,uuid)',
 $old$select exists (
    select 1
    from public.eva_client_auth_links link
    where link.empresa_id = p_empresa_id
      and link.client_id = v_actor_client
      and link.user_id = v_actor
      and link.status = 'ACTIVE'
  ) into v_link;$old$,
 $new$v_link:=private.eva_patient_scope_client_owned(v_actor,p_empresa_id,v_actor_client);$new$);
select private.eva_patient_scope_patch('public.eva_clinic_patient_readiness(uuid,uuid,uuid)',
 $old$select exists (
    select 1
    from public.eva_identity_profiles identity
    where identity.user_id = v_actor
      and identity.status = 'active'
      and private.eva_clinic_valid_cpf(identity.cpf_digits)
  ) into v_identity;$old$,
 $new$v_identity:=coalesce(private.eva_clinic_valid_cpf(private.eva_patient_identity_cpf(v_actor)),false);$new$);

-- Native onboarding still requires verified email, contract/customer equality,
-- consent version, paid receipts and separate provider gates. Binding supplies
-- only its exact identity and CLIENT, never an auth-link/profile mutation.
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_context()',
 $old$begin
 if v_actor is null$old$,
 $new$begin
 if private.eva_patient_principal_classified(auth.uid()) and not private.eva_patient_auth_session_allowed() then
  raise exception 'Native patient authentication denied' using errcode='42501'; end if;
 if v_actor is null$new$);
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_context()',
 $old$where c.source_lead_id=f.source_lead_id and c.commercial_snapshot ? 'preparationCommandId'$old$,
 $new$where c.source_lead_id=f.source_lead_id and c.commercial_snapshot ? 'preparationCommandId'
    and (not private.eva_patient_principal_classified(auth.uid()) or exists(
      select 1 from private.eva_patient_principal_scope(auth.uid(),c.empresa_id) s
      where s.client_id=c.source_lead_id and s.product_id=p.id))$new$);
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_register(uuid,uuid,uuid,uuid,text,timestamptz,text,text)',
 $old$select * into v_link from public.eva_client_auth_links where empresa_id=p_empresa_id and (client_id=v_client or user_id=v_actor) for update;$old$,
 $new$if private.eva_patient_principal_classified(p_actor_user_id) then
  if not exists(select 1 from private.eva_patient_principal_scope(p_actor_user_id,p_empresa_id) s
    where s.client_id=v_client and s.product_id=p_product_id and s.cpf_digits=p_cpf_digits) then
   raise exception 'Native patient identity mismatch' using errcode='42501'; end if;
 else
 select * into v_link from public.eva_client_auth_links where empresa_id=p_empresa_id and (client_id=v_client or user_id=v_actor) for update;$new$,
 $old$v_hash:=encode(sha256(convert_to(p_cpf_digits,'UTF8')),'hex');$old$,
 $new$end if;
 v_hash:=encode(sha256(convert_to(p_cpf_digits,'UTF8')),'hex');$new$);
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_register(uuid,uuid,uuid,uuid,text,timestamptz,text,text)',
 $old$if found then
   if v_row.product_id$old$,
 $new$if found then
   if private.eva_patient_principal_classified(p_actor_user_id) and not exists(
    select 1 from private.eva_patient_principal_scope(p_actor_user_id,p_empresa_id) s
    where s.client_id=v_row.client_id and s.product_id=p_product_id and s.cpf_digits=p_cpf_digits) then
    raise exception 'Native patient identity mismatch' using errcode='42501'; end if;
   if v_row.product_id$new$);

do $onboarding$
declare target text;
begin
 foreach target in array array[
  'public.eva_clinic_native_patient_onboarding_claim(uuid,uuid)',
  'public.eva_clinic_native_patient_onboarding_reconcile_context(uuid,uuid)'
 ] loop
  perform private.eva_patient_scope_patch(target::regprocedure,
   $old$exists(select 1 from public.eva_client_auth_links where empresa_id=v_row.empresa_id and client_id=v_row.client_id and user_id=v_actor and status='ACTIVE')$old$,
   $new$private.eva_patient_scope_client_owned(v_actor,v_row.empresa_id,v_row.client_id)$new$);
 end loop;
end; $onboarding$;
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_complete(uuid,text,text,text,text,text)',
 $old$exists(select 1 from public.eva_client_auth_links where empresa_id=v_row.empresa_id and client_id=v_row.client_id and user_id=v_row.actor_user_id and status='ACTIVE')$old$,
 $new$private.eva_patient_scope_client_owned(v_row.actor_user_id,v_row.empresa_id,v_row.client_id)$new$);
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_claim(uuid,uuid)',
 $old$if v_row.status='VERIFIED' then$old$,
 $new$if private.eva_patient_principal_classified(p_actor_user_id) and not exists(
  select 1 from private.eva_patient_principal_scope(p_actor_user_id,v_row.empresa_id) s
  where s.client_id=v_row.client_id and s.product_id=v_row.product_id) then
  raise exception 'Native patient auth link unavailable' using errcode='42501'; end if;
 if v_row.status='VERIFIED' then$new$);
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_complete(uuid,text,text,text,text,text)',
 $old$if v_row.status='VERIFIED' then$old$,
 $new$if not private.eva_patient_principal_mutation_allowed(v_row.actor_user_id) then
  raise exception 'Native patient completion denied' using errcode='42501'; end if;
 if private.eva_patient_principal_classified(v_row.actor_user_id) and not exists(
  select 1 from private.eva_patient_principal_scope(v_row.actor_user_id,v_row.empresa_id) s
  where s.client_id=v_row.client_id and s.product_id=v_row.product_id) then
  raise exception 'Native patient completion denied' using errcode='42501'; end if;
 if v_row.status='VERIFIED' then$new$);
select private.eva_patient_scope_patch('public.eva_clinic_native_patient_onboarding_document(uuid,uuid)',
 $old$select * into identity from public.eva_identity_profiles where user_id=actor and status='active';$old$,
 $new$select * into identity from private.eva_patient_identity_for_scope(actor) where status='active';
 if not private.eva_patient_scope_client_owned(actor,onboarding.empresa_id,onboarding.client_id) then
  raise exception 'Native patient document denied' using errcode='42501'; end if;$new$);

select private.eva_patient_scope_patch('public.eva_clinic_trial_provisioning_claim(uuid,uuid,boolean)',
 $old$select * into ip from public.eva_identity_profiles where user_id=t.actor_user_id;$old$,
 $new$ip:=private.eva_patient_identity_for_scope(t.actor_user_id);$new$);
select private.eva_patient_scope_patch('public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)',
 $old$select * into ip from public.eva_identity_profiles where user_id=t.actor_user_id;$old$,
 $new$ip:=private.eva_patient_identity_for_scope(t.actor_user_id);$new$);

-- Worker resolution is purpose-specific too. A canonical operational user is
-- never adopted as patient actor once the dedicated principal is reserved.
create function private.eva_patient_principal_for_client(p_empresa uuid,p_client uuid)
returns uuid language sql stable security definer set search_path='' as $$
 with candidates as (
  select b.patient_auth_user_id as user_id from private.eva_patient_principal_bindings b
   cross join lateral private.eva_patient_principal_scope(b.patient_auth_user_id,p_empresa) s
   where s.client_id=p_client
  union
  select l.user_id from public.eva_client_auth_links l where l.empresa_id=p_empresa
   and l.client_id=p_client and l.status='ACTIVE'
   and not private.eva_patient_principal_classified(l.user_id)
   and not exists(select 1 from private.eva_patient_principal_bindings b
    where b.canonical_identity_user_id=l.user_id and b.empresa_id=p_empresa and b.client_id=p_client)
 ) select case when count(*)=1 then min(user_id::text)::uuid end from candidates;
$$;
revoke all on function private.eva_patient_principal_for_client(uuid,uuid) from public,anon,authenticated,service_role;
select private.eva_patient_scope_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)',
 $old$select link.user_id into actor from public.eva_client_auth_links link join public.eva_identity_profiles identity on identity.user_id=link.user_id
   where link.empresa_id=b.empresa_id and link.client_id=b.client_id and link.status='ACTIVE' and identity.status='active'
    and private.eva_clinic_valid_cpf(identity.cpf_digits) and encode(extensions.digest(identity.cpf_digits,'sha256'),'hex')=b.provider_client_ref_hash;$old$,
 $new$actor:=private.eva_patient_principal_for_client(b.empresa_id,b.client_id);
  if not coalesce(private.eva_clinic_valid_cpf(private.eva_patient_identity_cpf(actor)),false)
   or encode(extensions.digest(private.eva_patient_identity_cpf(actor),'sha256'),'hex') is distinct from b.provider_client_ref_hash then
   actor:=null; end if;$new$);
select private.eva_patient_scope_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)',
 $old$select * into ip from public.eva_identity_profiles where user_id=actor;$old$,
 $new$ip:=private.eva_patient_identity_for_scope(actor);$new$);
do $holders$
declare target text;
begin
 foreach target in array array['public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)',
  'public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'] loop
  perform private.eva_patient_scope_patch(target::regprocedure,
   $old$select identity.cpf_digits into holder_cpf from public.eva_finance_contracts contract
    join public.eva_client_auth_links link on link.empresa_id=contract.empresa_id and link.client_id=contract.source_lead_id and link.status='ACTIVE'
    join public.eva_identity_profiles identity on identity.user_id=link.user_id and identity.status='active'$old$,
   $new$select identity.cpf_digits into holder_cpf from public.eva_finance_contracts contract
    cross join lateral private.eva_patient_identity_for_scope(
     private.eva_patient_principal_for_client(contract.empresa_id,contract.source_lead_id)) identity$new$);
 end loop;
end; $holders$;

-- These existing native read surfaces must not accept a JWT without its
-- existing BFF device/session proof merely because an exact binding exists.
do $read_gates$
declare target text;
begin
 foreach target in array array['public.eva_clinic_patient_readiness(uuid,uuid,uuid)',
  'public.eva_client_payment_snapshot(uuid,uuid)'] loop
  perform private.eva_patient_scope_patch(target::regprocedure,E'begin\n',
   E'begin\n if private.eva_patient_principal_classified(auth.uid()) and not private.eva_patient_auth_session_allowed() then\n  raise exception ''patient_scope_denied'' using errcode=''42501''; end if;\n');
 end loop;
end; $read_gates$;

select private.eva_patient_scope_patch('public.eva_patient_clinic_trial_eligibility()',
 $old$select encode(extensions.digest(ip.cpf_digits,'sha256'),'hex') into h from public.eva_identity_profiles ip where ip.user_id=uid;$old$,
 $new$h:=encode(extensions.digest(private.eva_patient_identity_cpf(uid),'sha256'),'hex');$new$);
select private.eva_patient_scope_patch('public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text)',
 $old$if q.id is null or p_version is distinct from q.financial_version then$old$,
 $new$if q.id is null or p_version is distinct from q.financial_version
  or not private.eva_patient_principal_mutation_allowed(q.actor_user_id)
  or (private.eva_patient_principal_classified(q.actor_user_id)
   and not exists(select 1 from private.eva_patient_principal_scope(q.actor_user_id,q.empresa_id) s
    where s.client_id=q.client_id and s.product_id=q.product_id
     and encode(extensions.digest(s.cpf_digits,'sha256'),'hex')=q.cpf_sha256)) then$new$);

-- Dependent principal associations are explicitly outside this first cut.
select private.eva_patient_scope_patch('public.eva_patient_plan_claim_dependent()',
 $old$begin
 if not coalesce(private.eva_patient_plan_actor(uid),false)$old$,
 $new$begin
 if private.eva_patient_principal_classified(uid) then
  raise exception 'patient_dependent_principal_not_supported' using errcode='42501'; end if;
 if not coalesce(private.eva_patient_plan_actor(uid),false)$new$);

do $mutation_locks$
declare target text;
begin
 foreach target in array array[
  'public.eva_patient_plan_checkout_command(uuid,text,jsonb)',
  'public.eva_patient_plan_subscription_command(uuid,text,jsonb)',
  'public.eva_clinic_native_patient_onboarding_register(uuid,uuid,uuid,uuid,text,timestamptz,text,text)',
  'public.eva_clinic_native_patient_onboarding_claim(uuid,uuid)',
  'public.eva_clinic_trial_provisioning_claim(uuid,uuid,boolean)',
  'public.eva_clinic_trial_provisioning_complete(uuid,uuid,text,text,text,text)',
  'public.eva_clinic_emergency_session_claim(uuid,uuid,uuid,uuid,uuid)',
  'public.eva_clinic_financial_sync_command(uuid,uuid,text,jsonb)'
 ] loop
  perform private.eva_patient_scope_patch(target::regprocedure,E'begin\n',
   E'begin\n if not private.eva_patient_principal_mutation_allowed(p_actor_user_id) then\n  raise exception ''patient_scope_denied'' using errcode=''42501''; end if;\n');
 end loop;
end; $mutation_locks$;
select private.eva_patient_scope_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)',
 $old$if actor is null then continue; end if;$old$,
 $new$if actor is null or not private.eva_patient_principal_mutation_allowed(actor) then continue; end if;$new$);
select private.eva_patient_scope_patch('public.eva_clinic_appointment_request(uuid,uuid,uuid,text,date,text,text,text)',
 $old$begin
  if v_user is null$old$,
 $new$begin
  if not private.eva_patient_principal_mutation_allowed(auth.uid())
   or (private.eva_patient_principal_classified(auth.uid()) and not private.eva_patient_auth_session_allowed()) then
   raise exception 'Beneficiary operation denied' using errcode='42501'; end if;
  if v_user is null$new$);

drop function private.eva_patient_scope_patch(regprocedure,text,text,text,text);
notify pgrst, 'reload schema';
commit;
