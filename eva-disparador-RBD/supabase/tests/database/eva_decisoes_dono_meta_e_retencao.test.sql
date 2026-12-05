-- Synthetic database contract only: no patient, provider, or production data.
-- Decisões do dono (20261028260000): meta de receita líquida da empresa e guarda de 5 anos
-- (cadastro incompleto do portal retido sob flag, lembrete da N1 usando o dado retido,
-- exclusão/anonimização LGPD, candidatos de retenção só a partir de 5 anos).
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Superfície, flag e padrões ───────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.signup_lead_retention'),
  false, 'signup retention flag starts off');
select ok(has_function_privilege('service_role', 'public.eva_signup_lead_retained_erase(text)', 'execute')
  and not has_function_privilege('authenticated', 'public.eva_signup_lead_retained_erase(text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_signup_lead_retained_erase(text)', 'execute'),
  'erase RPC is service_role only');
select ok(has_function_privilege('authenticated', 'public.eva_company_goal_set(uuid,date,bigint,text)', 'execute')
  and has_function_privilege('service_role', 'public.eva_company_goal_set(uuid,date,bigint,text)', 'execute')
  and not has_function_privilege('anon', 'public.eva_company_goal_set(uuid,date,bigint,text)', 'execute'),
  'goal RPC is for signed-in users and service_role, never anon');
select ok(not has_table_privilege('authenticated', 'private.eva_signup_lead_retained', 'select')
  and not has_table_privilege('anon', 'private.eva_signup_lead_retained', 'select')
  and not has_table_privilege('service_role', 'private.eva_signup_lead_retained', 'select'),
  'retained table is not readable through the API');
select ok(not has_function_privilege('authenticated', 'private.eva_followup_signup_retained(integer)', 'execute')
  and not has_function_privilege('anon', 'private.eva_followup_signup_retained(integer)', 'execute'),
  'retained reminder source is not an API surface');
select ok(pg_get_functiondef('public.refresh_retention_candidates_for_service(integer,uuid)'::regprocedure) like '%5 years%'
  and pg_get_functiondef('public.refresh_retention_candidates_for_service(integer,uuid)'::regprocedure) not like '%12 months%',
  'retention listing uses 5 years and no 12-month window');
select ok(pg_get_functiondef('public.refresh_retention_candidates_for_service(integer,uuid)'::regprocedure) not like '%blacklist%',
  'opt-out (blacklist) never enters the retention review');
select ok(pg_get_functiondef('public.eva_followup_candidates(integer)'::regprocedure) like '%eva_contact_whatsapp_blocked%',
  'opt-out still blocks every follow-up candidate');

-- ── Fixtures ──────────────────────────────────────────────────────────────────────────────
insert into public.crm_empresas(id, name, slug) values
 ('d1000000-0000-4000-8000-000000000001', 'Synthetic dec co', 'synthetic-dec-co');
insert into auth.users(id, aud, role, email, created_at, updated_at) values
 ('d1000000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', 'dec.owner@example.invalid', now(), now()),
 ('d1000000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', 'dec.patient@example.invalid', now(), now());
insert into public.profiles(id, name, active) values ('d1000000-0000-4000-8000-0000000000a1', 'Synthetic owner', true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values ('d1000000-0000-4000-8000-000000000001','d1000000-0000-4000-8000-0000000000a1','admin',true);
insert into public.agents(id, user_id, name, status) values
 ('d1000000-0000-4000-8000-0000000000b1', 'd1000000-0000-4000-8000-0000000000a1', 'Synthetic agent', 'active');
insert into public.devices(id, user_id, name, instance_name, status) values
 ('d1000000-0000-4000-8000-0000000000c1', 'd1000000-0000-4000-8000-0000000000a1', 'Synthetic chip', 'synthetic-dec-chip', 'connected');

create function pg_temp.challenge(p_id uuid, p_phone text, p_status text, p_age interval default interval '30 minutes')
returns void language sql as $$
  insert into private.eva_patient_self_registration_challenges(
    id, challenge_sha256, full_name, phone, phone_key_hash, request_ip_hash, consent_version,
    status, route_empresa_id, created_at, expires_at, bound_user_id, completed_at)
  values (p_id, md5(p_id::text) || md5(p_id::text || 'x'), 'Ana Souza', p_phone,
          md5(coalesce(p_phone, 'x')) || md5(coalesce(p_phone, 'y')), repeat('a', 64),
          'portal-patient-registration-v1', p_status, 'd1000000-0000-4000-8000-000000000001',
          now() - p_age, now() + interval '10 minutes',
          case when p_status = 'COMPLETED' then 'd1000000-0000-4000-8000-0000000000a2'::uuid end,
          case when p_status = 'COMPLETED' then now() end);
$$;
create function pg_temp.consent(p_id uuid) returns void language sql as $$
  insert into private.eva_patient_self_registration_consents(challenge_id, consent_version, request_ip_hash)
  values (p_id, 'portal-patient-registration-v1', repeat('a', 64));
$$;

-- ── Flag desligada: o desafio é apagado e nada é retido ──────────────────────────────────
select pg_temp.challenge('d2000000-0000-4000-8000-000000000001', '5541999920001', 'OTP_DELIVERED');
select pg_temp.consent('d2000000-0000-4000-8000-000000000001');
update private.eva_patient_self_registration_challenges
   set status = 'EXPIRED', full_name = null, phone = null where id = 'd2000000-0000-4000-8000-000000000001';
select is((select count(*)::integer from private.eva_signup_lead_retained), 0,
  'flag off: expiry scrubs the challenge and retains nothing');

-- ── Flag ligada na empresa: retém só com consentimento registrado e sem concluir ─────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('d1000000-0000-4000-8000-000000000001', 'eva.signup_lead_retention', true);

select pg_temp.challenge('d2000000-0000-4000-8000-000000000002', '5541999920002', 'OTP_DELIVERED');
select pg_temp.consent('d2000000-0000-4000-8000-000000000002');
update private.eva_patient_self_registration_challenges
   set status = 'EXPIRED', full_name = null, phone = null where id = 'd2000000-0000-4000-8000-000000000002';
select is((select count(*)::integer from private.eva_signup_lead_retained where phone = '5541999920002'), 1,
  'flag on: an abandoned signup is retained after the challenge is scrubbed');
select ok((select retain_until between started_at + interval '5 years' - interval '1 minute'
                                   and started_at + interval '5 years' + interval '1 minute'
             from private.eva_signup_lead_retained where phone = '5541999920002'),
  'retained for 5 years from the start of the signup');
select ok((select phone is null and full_name is null from private.eva_patient_self_registration_challenges
            where id = 'd2000000-0000-4000-8000-000000000002'),
  'the challenge itself is still scrubbed (OTP security unchanged)');

select pg_temp.challenge('d2000000-0000-4000-8000-000000000003', '5541999920003', 'OTP_DELIVERED');
update private.eva_patient_self_registration_challenges
   set status = 'EXPIRED', full_name = null, phone = null where id = 'd2000000-0000-4000-8000-000000000003';
select is((select count(*)::integer from private.eva_signup_lead_retained where phone_key_hash = md5('5541999920003') || md5('5541999920003')), 0,
  'no recorded consent: nothing is retained');

select pg_temp.challenge('d2000000-0000-4000-8000-000000000004', '5541999920004', 'OTP_DELIVERED');
select pg_temp.consent('d2000000-0000-4000-8000-000000000004');
update private.eva_patient_self_registration_challenges
   set status = 'COMPLETED', full_name = null, phone = null, completed_at = now(),
       bound_user_id = 'd1000000-0000-4000-8000-0000000000a2'
 where id = 'd2000000-0000-4000-8000-000000000004';
select is((select count(*)::integer from private.eva_signup_lead_retained where challenge_id = 'd2000000-0000-4000-8000-000000000004'), 0,
  'a completed signup is not retained here');

-- ── Lembrete da N1 usa o dado retido ─────────────────────────────────────────────────────
insert into public.conversations(id, agent_id, device_id, contact_number, contact_name, empresa_id, last_message_at, created_at) values
 ('d3000000-0000-4000-8000-0000000000d1', 'd1000000-0000-4000-8000-0000000000b1', 'd1000000-0000-4000-8000-0000000000c1',
  '5541999920002', 'Ana Souza', 'd1000000-0000-4000-8000-000000000001', now() - interval '20 minutes', now() - interval '30 minutes');
create temp table dec_zone as select
  (select name from pg_timezone_names where name like 'Etc/GMT%'
    and (now() at time zone name)::time between time '11:00' and time '15:00' limit 1) as noon;
grant select on dec_zone to service_role;
insert into private.eva_followup_settings(empresa_id, enabled, business_start, business_end, business_days, min_gap_minutes, timezone)
 values ('d1000000-0000-4000-8000-000000000001', true, '00:00', '23:59', '{1,2,3,4,5,6,7}', 5, (select noon from dec_zone));

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind = 'signup_incomplete' and subject_ref = 'd2000000-0000-4000-8000-000000000002'), 1,
  'the signup reminder is a candidate from the retained phone, after the challenge was scrubbed');
select is((select vars->>'nome' from public.eva_followup_candidates(50)
  where touch_kind = 'signup_incomplete' limit 1), ' Ana', 'the reminder greets by first name');

-- Quem concluiu o cadastro depois não recebe o lembrete.
reset role;
select pg_temp.challenge('d2000000-0000-4000-8000-000000000005', '5541999920002', 'COMPLETED', interval '5 minutes');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is((select count(*)::integer from public.eva_followup_candidates(50)
  where touch_kind = 'signup_incomplete'), 0, 'a later completed signup cancels the reminder');

-- ── LGPD: exclusão/anonimização por pedido ──────────────────────────────────────────────
select throws_ok($$select public.eva_signup_lead_retained_erase('123')$$, '22023', 'signup_retention_phone_invalid',
  'erase refuses an invalid phone');
select is(public.eva_signup_lead_retained_erase('(55) 41 99992-0002'), 1, 'erase anonymizes the retained signup');
reset role;
select ok((select phone is null and full_name is null and erased_at is not null
                  and erasure_reason = 'DATA_SUBJECT_REQUEST'
             from private.eva_signup_lead_retained where challenge_id = 'd2000000-0000-4000-8000-000000000002'),
  'erased row keeps no name or phone');
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select throws_ok($$select public.eva_signup_lead_retained_erase('5541999920002')$$, '42501', null,
  'signed-in users cannot erase retained rows directly');
reset role;

-- ── Passados 5 anos, a rotina de retenção anonimiza ─────────────────────────────────────
select pg_temp.challenge('d2000000-0000-4000-8000-000000000006', '5541999920006', 'OTP_DELIVERED', interval '5 years 2 days');
select pg_temp.consent('d2000000-0000-4000-8000-000000000006');
update private.eva_patient_self_registration_challenges
   set status = 'EXPIRED', full_name = null, phone = null where id = 'd2000000-0000-4000-8000-000000000006';
select is((select count(*)::integer from private.eva_signup_lead_retained
            where challenge_id = 'd2000000-0000-4000-8000-000000000006' and erased_at is null), 1,
  'a signup older than 5 years is captured with an expired date');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select lives_ok($$select public.refresh_retention_candidates_for_service(10, null)$$,
  'the retention routine runs');
reset role;
select ok((select erased_at is not null and phone is null and erasure_reason = 'RETENTION_5Y_EXPIRED'
             from private.eva_signup_lead_retained where challenge_id = 'd2000000-0000-4000-8000-000000000006'),
  'the retention routine anonymizes what passed 5 years');

-- ── Meta de receita líquida ─────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_company_goal_set('d1000000-0000-4000-8000-000000000001', date_trunc('month', current_date)::date, 5000000)->>'targetCents',
  '5000000', 'goal RPC saves the net revenue goal');
reset role;
select is((select count(*)::integer from private.eva_sales_quotas
            where empresa_id = 'd1000000-0000-4000-8000-000000000001' and owner_type = 'company'
              and metric_key = 'net_revenue' and target_cents = 5000000 and ramp_percent = 100), 1,
  'the goal is one company quota with the net_revenue indicator');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_company_goal_set('d1000000-0000-4000-8000-000000000001', date_trunc('month', current_date)::date, 7000000);
reset role;
select is((select count(*)::integer from private.eva_sales_quotas
            where empresa_id = 'd1000000-0000-4000-8000-000000000001' and metric_key = 'net_revenue'), 1,
  'saving again replaces the goal, never duplicates it');
select is((select target_cents from private.eva_sales_quotas
            where empresa_id = 'd1000000-0000-4000-8000-000000000001' and metric_key = 'net_revenue'), 7000000::bigint,
  'the new value wins');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select throws_ok($$select public.eva_company_goal_set('d1000000-0000-4000-8000-000000000001', date_trunc('month', current_date)::date + 1, 100)$$,
  '22023', null, 'goal RPC only accepts the first day of a month');
select throws_ok($$select public.eva_company_goal_set('d1000000-0000-4000-8000-000000000001', date_trunc('month', current_date)::date, -1)$$,
  '22023', null, 'goal RPC refuses a negative target');
select public.eva_company_goal_set('d1000000-0000-4000-8000-000000000001', date_trunc('month', current_date)::date, 0);
reset role;
select is((select count(*)::integer from private.eva_sales_quotas
            where empresa_id = 'd1000000-0000-4000-8000-000000000001' and metric_key = 'net_revenue'), 0,
  'a zero target removes the goal');
select is((select count(*)::integer from private.eva_management_command_audit
            where empresa_id = 'd1000000-0000-4000-8000-000000000001' and command_name = 'eva_company_goal_set'), 3,
  'every change leaves an audit trail');
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"d1000000-0000-4000-8000-0000000000a2","role":"authenticated"}', true);
select throws_ok($$select public.eva_company_goal_set('d1000000-0000-4000-8000-000000000001', date_trunc('month', current_date)::date, 100)$$,
  '42501', null, 'a user without goals.manage cannot set the goal');
reset role;

select * from finish();
rollback;
