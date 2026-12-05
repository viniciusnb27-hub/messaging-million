-- The separate-principal decision fingerprint sealed the candidate's exact
-- auth.users.phone_confirmed_at. GoTrue rewrites that timestamp on every SMS
-- verifyOtp, which is exactly the proof required to activate a PENDING binding,
-- so activation (and verify_fail) always saw a drifted fingerprint and returned
-- '{}'. Seal only whether the phone is confirmed; every other component is kept.
begin;

create or replace function private.eva_patient_principal_fingerprint(p_canonical uuid,p_patient uuid,p_empresa uuid,p_client uuid)
returns text language sql stable security definer set search_path='' as $$
 select encode(sha256(convert_to(jsonb_build_object(
 'identity',(select to_jsonb(i) from public.eva_identity_profiles i where i.user_id=p_canonical),
 'candidate',(select jsonb_build_object('id',u.id,'phone',u.phone,'confirmed',u.phone_confirmed_at is not null,'ban',u.banned_until,'metadata',u.raw_app_meta_data) from auth.users u where u.id=p_patient),
 'client',(select to_jsonb(l) from public.crm_leads l where l.id=p_client and l.empresa_id=p_empresa),
 'config',(select jsonb_agg(to_jsonb(c) order by c.product_id) from public.eva_clinic_product_config c where c.empresa_id=p_empresa),
 'links',(select jsonb_agg(to_jsonb(a) order by a.id) from public.eva_client_auth_links a where a.user_id=p_canonical or a.client_id=p_client),
 'providers',(select jsonb_agg(to_jsonb(b) order by b.id) from public.eva_clinic_provider_bindings b where b.empresa_id=p_empresa and b.client_id=p_client),
 'financeCustomers',(select jsonb_agg(to_jsonb(f) order by f.id) from public.eva_finance_customers f where f.empresa_id=p_empresa and f.source_lead_id=p_client),
 'financeContracts',(select jsonb_agg(to_jsonb(f) order by f.id) from public.eva_finance_contracts f where f.empresa_id=p_empresa and f.source_lead_id=p_client),
 'historicalReservations',(select jsonb_agg(to_jsonb(n) order by n.challenge_id) from private.eva_patient_registration_native n where n.user_id=p_patient),
 'historicalChallenges',(select jsonb_agg(to_jsonb(c) order by c.id) from private.eva_patient_self_registration_challenges c
   join private.eva_patient_registration_native n on n.challenge_id=c.id where n.user_id=p_patient)
 )::text,'UTF8')),'hex');
$$;
revoke all on function private.eva_patient_principal_fingerprint(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- PENDING decisions sealed under the old formula can never activate, and a
-- binding row (in any status) blocks a new decision for the same accounts.
-- Re-seal only PENDING rows whose current state still passes the full target
-- and candidate checks; PENDING grants nothing until native OTP activation.
update private.eva_patient_principal_bindings b
   set decision_fingerprint=private.eva_patient_principal_fingerprint(b.canonical_identity_user_id,b.patient_auth_user_id,b.empresa_id,b.client_id),
       updated_at=clock_timestamp()
 where b.status='PENDING'
   and private.eva_patient_principal_target_valid(b.canonical_identity_user_id,b.patient_auth_user_id,b.empresa_id,b.client_id,b.product_id)
   and private.eva_patient_principal_candidate_clean(b.patient_auth_user_id,b.reviewed_registration_ids);

commit;
