-- Patient self-registration: why a sign-up was refused, kept by the database.
--
-- 24/10: two real people could not register on the patient portal and nothing
-- was recorded. registration_reserve answers every refusal with '{}' (no
-- reason), the Edge answers the browser with a neutral 202 (by design: an
-- anonymous caller must not learn whether a CPF or phone has an account), and
-- the only trace was a "reserve_refused" line in the function log.
--
-- 1. registration_reserve is not changed at all: same gates, same answers
--    ('{}' for every refusal). A separate service-role action,
--    registration_refusal_reason, called by the Edge only after a refusal
--    with the same payload, classifies it (rollout_disabled, invalid_payload,
--    phone_has_account, cpf_has_account, reservation_mismatch, resend_refused,
--    phone_pending, rate_limited, no_route, refused). It reserves, binds and
--    sends nothing. The caller is service_role only (the Edge behind the
--    patient BFF); the browser never sees it. With phone_has_account or
--    cpf_has_account the Edge tells the BFF, which asks for a login code for
--    that CPF through the existing "request" action (same eligibility and
--    limits as "Entrar com código"), so the code goes to the WhatsApp already
--    on file and the patient signs in instead of waiting for nothing.
-- 2. registration_attempt_log stores one row per refused step: step, reason
--    code and time only (no name, CPF, phone, hash, IP or token). Rows older
--    than 90 days are deleted on write; at most 5000 rows per hour are kept,
--    so a flood cannot grow the table without bound.
--
-- Additive: one private table and a new wrapper over the current
-- private.eva_patient_auth_command (renamed, revoked). No provider, secret,
-- flag or Edge Function is touched by this file.
begin;

create table private.eva_patient_registration_attempts (
  id bigint generated always as identity primary key,
  step text not null check (step in ('start','complete')),
  reason text not null check (reason ~ '^[a-z0-9_]{2,64}$'),
  created_at timestamptz not null default now()
);
create index eva_patient_registration_attempts_created_at_idx
  on private.eva_patient_registration_attempts(created_at);
alter table private.eva_patient_registration_attempts enable row level security;
revoke all on table private.eva_patient_registration_attempts from public, anon, authenticated;
grant select on table private.eva_patient_registration_attempts to service_role;
create policy eva_patient_registration_attempts_service_read
  on private.eva_patient_registration_attempts for select to service_role using (true);

-- The reason of a refused registration_reserve, checked in the order the
-- current function applies its gates. Called only by the wrapper below.
create function private.eva_patient_registration_refusal_reason(p_payload jsonb)
returns text language plpgsql stable security invoker set search_path='' as $$
declare
  v_phone text:=regexp_replace(coalesce(p_payload->>'phone',''),'[^0-9]','','g');
  v_cpf text:=regexp_replace(coalesce(p_payload->>'cpf_digits',''),'[^0-9]','','g');
  v_phone_hash text:=p_payload->>'phone_key_hash';
  v_cpf_hash text:=p_payload->>'cpf_key_hash';
  v_ip text:=p_payload->>'ip_hash';
begin
  if not exists(select 1 from private.eva_patient_auth_rollout where singleton and enabled_at is not null) then
    return 'rollout_disabled';
  end if;
  if v_phone !~ '^[0-9]{10,15}$' or not private.eva_clinic_valid_cpf(v_cpf)
    or coalesce(v_phone_hash,'') !~ '^[0-9a-f]{64}$' or coalesce(v_cpf_hash,'') !~ '^[0-9a-f]{64}$'
    or coalesce(v_ip,'') !~ '^[0-9a-f]{64}$' then
    return 'invalid_payload';
  end if;
  if exists(select 1 from public.eva_identity_profiles
      where regexp_replace(coalesce(phone,''),'[^0-9]','','g')=v_phone)
    or exists(select 1 from auth.users u
      where regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=v_phone
        and (exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=u.id)
          or exists(select 1 from public.eva_identity_profiles i where i.user_id=u.id)
          or exists(select 1 from public.profiles p where p.id=u.id)
          or exists(select 1 from public.user_roles r where r.user_id=u.id)
          or exists(select 1 from public.crm_empresa_members m where m.user_id=u.id)
          or exists(select 1 from public.eva_client_auth_links l where l.user_id=u.id))) then
    return 'phone_has_account';
  end if;
  if exists(select 1 from public.eva_identity_profiles where cpf_digits=v_cpf) then
    return 'cpf_has_account';
  end if;
  if exists(select 1 from private.eva_patient_registration_native where token_hash=p_payload->>'token_hash') then
    return case when coalesce((p_payload->>'resend')::boolean,false) then 'resend_refused' else 'reservation_mismatch' end;
  end if;
  if coalesce((p_payload->>'resend')::boolean,false) then return 'resend_refused'; end if;
  if exists(select 1 from private.eva_patient_self_registration_challenges where phone_key_hash=v_phone_hash
      and status in ('PENDING_DELIVERY','OTP_ISSUED','OTP_DELIVERED','VERIFIED','NATIVE_PENDING')) then
    return 'phone_pending';
  end if;
  if (select count(*) from private.eva_patient_self_registration_challenges where request_ip_hash=v_ip and created_at>now()-interval '1 hour')>=10
    or (select count(*) from private.eva_patient_self_registration_challenges where cpf_key_hash=v_cpf_hash and created_at>now()-interval '1 hour')>=3
    or (select count(*) from private.eva_patient_self_registration_challenges where phone_key_hash=v_phone_hash and created_at>now()-interval '1 hour')>=3
    or (select count(*) from private.eva_patient_registration_native where browser_hash=p_payload->>'browser_hash' and created_at>now()-interval '1 hour')>=5 then
    return 'rate_limited';
  end if;
  if not exists(select 1 from private.eva_patient_self_registration_active_route()) then return 'no_route'; end if;
  return 'refused';
end; $$;
revoke all on function private.eva_patient_registration_refusal_reason(jsonb) from public, anon, authenticated, service_role;

alter function private.eva_patient_auth_command(text,jsonb) rename to eva_patient_auth_command_pre_refusal_reason;
revoke all on function private.eva_patient_auth_command_pre_refusal_reason(text,jsonb) from public, anon, authenticated, service_role;

create function private.eva_patient_auth_command(p_action text, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  if p_action in ('registration_attempt_log','registration_refusal_reason')
    and auth.role() is distinct from 'service_role' then
    raise exception 'patient_auth_denied' using errcode='42501';
  end if;
  -- Read-only: why the registration_reserve just answered '{}' refused.
  if p_action='registration_refusal_reason' then
    return jsonb_build_object('reason',private.eva_patient_registration_refusal_reason(p_payload));
  end if;
  if p_action='registration_attempt_log' then
    if p_payload->>'step' in ('start','complete') and coalesce(p_payload->>'reason','') ~ '^[a-z0-9_]{2,64}$' then
      delete from private.eva_patient_registration_attempts where created_at<now()-interval '90 days';
      if (select count(*) from private.eva_patient_registration_attempts where created_at>now()-interval '1 hour')<5000 then
        insert into private.eva_patient_registration_attempts(step,reason) values(p_payload->>'step',p_payload->>'reason');
      end if;
    end if;
    return '{}'::jsonb;
  end if;
  -- Every other action, registration_reserve included, is unchanged.
  return private.eva_patient_auth_command_pre_refusal_reason(p_action,p_payload);
end; $$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public, anon, authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;

notify pgrst, 'reload schema';
commit;
