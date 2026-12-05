begin;

-- A timed-out/ambiguous provider acknowledgement can leave a real Auth OTP
-- unusable even when the patient received it: native registration then stays
-- FAILED and the BFF refuses to call Auth.verifyOtp. Permit only the exact
-- pending registration whose current send has a durable delivery_unknown
-- receipt to attempt verification. Supabase Auth remains the sole OTP verifier;
-- this transition never validates an OTP or creates a session.
alter function private.eva_patient_auth_command(text,jsonb)
  rename to eva_patient_auth_command_pre_ambiguous_delivery;
revoke all on function private.eva_patient_auth_command_pre_ambiguous_delivery(text,jsonb)
  from public,anon,authenticated,service_role;

create function private.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_hash text:=p_payload->>'token_hash';
  v_browser text:=p_payload->>'browser_hash';
  v_armed boolean:=false;
  v_result jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'patient_auth_denied' using errcode='42501';
  end if;

  if p_action='registration_verify_reserve'
    and coalesce(v_hash,'') ~ '^[0-9a-f]{64}$'
    and coalesce(v_browser,'') ~ '^[0-9a-f]{64}$' then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-auth:global',0));
    update private.eva_patient_auth_challenges n
       set status='SENT'
      from private.eva_patient_registration_native e
      join private.eva_patient_self_registration_challenges c on c.id=e.challenge_id
      join auth.users u on u.id=e.user_id
     where n.token_hash=v_hash
       and n.status='FAILED'
       and n.attempts<5
       and n.verify_lease is null
       and (n.verify_lease_until is null or n.verify_lease_until<=now())
       and n.expires_at>now()
       and n.browser_hash=v_browser
       and e.token_hash=n.token_hash
       and e.browser_hash=n.browser_hash
       and e.user_id=n.user_id
       and e.status='PENDING'
       and e.expires_at>now()
       and e.send_attempts>0
       and e.send_claimed_generation=e.send_attempts
       and c.status='NATIVE_PENDING'
       and c.expires_at>now()
       and c.phone_key_hash=n.identifier_hash
       and c.route_empresa_id=n.empresa_id
       and regexp_replace(coalesce(u.phone,''),'[^0-9]','','g')=c.phone
       and u.phone_confirmed_at is null
       and u.raw_app_meta_data->>'eva_patient_native_registration'='true'
       and u.raw_app_meta_data->>'eva_patient_self_registration_challenge_id'=c.id::text
       and coalesce(u.banned_until,now()-interval '1 second')<now()
       and not exists(select 1 from private.eva_patient_auth_accounts a where a.user_id=e.user_id)
       and not exists(select 1 from public.profiles p where p.id=e.user_id)
       and not exists(select 1 from public.user_roles r where r.user_id=e.user_id)
       and not exists(select 1 from public.crm_empresa_members m where m.user_id=e.user_id)
       and not exists(select 1 from public.eva_identity_profiles i where i.user_id=e.user_id)
       and not exists(select 1 from public.eva_client_auth_links l where l.user_id=e.user_id)
       and exists(
         select 1 from private.eva_patient_self_registration_consents s
          where s.challenge_id=c.id
            and s.consent_version=c.consent_version
            and s.channel='PATIENT_PORTAL'
            and s.request_ip_hash=c.request_ip_hash
       )
       and exists(
         select 1 from private.eva_patient_self_registration_active_route() r
          where r.empresa_id=n.empresa_id
            and r.agent_id=c.route_agent_id
            and r.device_id=c.device_id
       )
       and exists(
         select 1
           from private.eva_patient_auth_hook_receipts h
           join public.message_delivery_outbox o on o.id=h.outbox_id
          where h.challenge_hash=e.token_hash
            and o.source='clinic_first_access_otp'
            and o.idempotency_key='patient-native-registration:'||e.token_hash||':'||e.send_attempts::text
            and o.status='delivery_unknown'
       )
    returning true into v_armed;

    if coalesce(v_armed,false) then
      -- Reuse the established bounded reservation/lease implementation. If
      -- its remaining guards reject the attempt, restore FAILED atomically.
      v_result:=private.eva_patient_auth_command_pre_ambiguous_delivery(p_action,p_payload);
      if coalesce(v_result->>'lease','')='' then
        update private.eva_patient_auth_challenges
           set status='FAILED'
         where token_hash=v_hash and status='SENT' and verify_lease is null;
      end if;
      return v_result;
    end if;
  end if;

  return private.eva_patient_auth_command_pre_ambiguous_delivery(p_action,p_payload);
end;
$$;
revoke all on function private.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function private.eva_patient_auth_command(text,jsonb) to service_role;

create or replace function public.eva_patient_auth_command(p_action text,p_payload jsonb)
returns jsonb language sql security definer set search_path=''
as $$ select private.eva_patient_auth_command(p_action,p_payload); $$;
revoke all on function public.eva_patient_auth_command(text,jsonb) from public,anon,authenticated;
grant execute on function public.eva_patient_auth_command(text,jsonb) to service_role;
notify pgrst,'reload schema';
commit;
