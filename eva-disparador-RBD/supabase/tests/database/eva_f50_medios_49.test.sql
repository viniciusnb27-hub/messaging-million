-- Synthetic database contract only: no patient, provider, or production data.
-- 20261031242300 (Trem 50): trava do handoff no redeem repetido e limite de extras por empresa.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── 1. Redeem repetido trava a linha do handoff antes de contar ─────────────────────────────
select ok(pg_get_functiondef('private.eva_patient_limited_first_access_apply(text,jsonb)'::regprocedure)
    like '%h.expires_at>v_now' || chr(10) || '      for update of h;%',
  'o select do handoff no redeem repetido usa for update');
select ok((select prosecdef and not has_function_privilege('service_role', p.oid, 'EXECUTE')
             from pg_proc p where p.oid = 'private.eva_patient_limited_first_access_apply(text,jsonb)'::regprocedure),
  'apply continua DEFINER e sem EXECUTE para a API');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
insert into public.crm_empresas(id,name,slug) values('f5010000-0000-4000-8000-000000000001','F50 redeem','f50-redeem');
create temp table c as select gen_random_uuid() id, gen_random_uuid() hid;
-- FKs desligadas também nas chamadas: o fixture não monta conversa, agente e chip reais.
set local session_replication_role = replica;
insert into private.eva_patient_first_access_challenges
  (id,empresa_id,product_id,lead_id,conversation_id,inbound_message_id,agent_id,device_id,command_id,status,expires_at,consumed_at)
select (select id from c),'f5010000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),
  gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),'CLINIC_HANDOFF_REDEEMED',now()+interval '1 hour',now();
insert into private.eva_patient_whatsapp_clinic_guest_handoffs
  (id,challenge_id,empresa_id,product_id,lead_id,conversation_id,command_id,cpf_sha256,guest_state,expires_at)
select (select hid from c),(select id from c),'f5010000-0000-4000-8000-000000000001',gen_random_uuid(),gen_random_uuid(),
  gen_random_uuid(),gen_random_uuid(),encode(sha256(convert_to('52998224725','UTF8')),'hex'),'INITIAL_ACCESS_ONLY',
  now()+interval '1 hour';
select is(public.eva_patient_limited_first_access_command('redeem',
    jsonb_build_object('challenge_id',(select id from c),'cpf_digits','52998224725'))->>'handoffId',
  (select hid::text from c), 'o CPF confirmado recupera o link');
select is(public.eva_patient_limited_first_access_command('redeem',
    jsonb_build_object('challenge_id',(select id from c),'cpf_digits','11144477735')),'{}'::jsonb,
  'outro CPF é recusado');
select is((select redeem_failed_attempts from private.eva_patient_whatsapp_clinic_guest_handoffs where id=(select hid from c)),1,
  'o CPF recusado conta uma tentativa');
do $$ begin
  for i in 1..6 loop
    perform public.eva_patient_limited_first_access_command('redeem',
      jsonb_build_object('challenge_id',(select id from c),'cpf_digits','11144477735'));
  end loop;
end $$;
select is((select redeem_failed_attempts from private.eva_patient_whatsapp_clinic_guest_handoffs where id=(select hid from c)),5,
  'o contador para em 5');
select is(public.eva_patient_limited_first_access_command('redeem',
    jsonb_build_object('challenge_id',(select id from c),'cpf_digits','52998224725')),'{}'::jsonb,
  'travado: nem o CPF confirmado entra');
set local session_replication_role = origin;

-- ── 2. Limite de 10 extras conta só a empresa dos alertas ───────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('f5020000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
   'f50-owner@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('f5020000-0000-4000-8000-000000000001', 'F50 owner', 'f50-owner@example.test', true)
on conflict (id) do update set active = true;
insert into public.user_roles (user_id, role) values ('f5020000-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner (singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f5020000-0000-4000-8000-000000000001', true, 'f5020000-0000-4000-8000-000000000001', 'pgTAP F50 fixture')
on conflict (singleton) do update
  set user_id = excluded.user_id, active = true, appointed_by = excluded.appointed_by,
      appointment_reason = excluded.appointment_reason;
insert into public.crm_empresas (id, name, slug, active) values
  ('f5030000-0000-4000-8000-000000000001', 'F50 alertas', 'f50-alertas', true),
  ('f5030000-0000-4000-8000-000000000002', 'F50 outra', 'f50-outra', true);
insert into private.eva_clevel_alert_settings (singleton, empresa_id, window_start, window_end, cooldown_minutes)
values (true, 'f5030000-0000-4000-8000-000000000001', '07:00', '22:00', 60)
on conflict (singleton) do update set empresa_id = excluded.empresa_id;
delete from private.eva_clevel_alert_recipients;
-- 10 extras de OUTRA empresa não ocupam o limite desta.
insert into private.eva_clevel_alert_recipients (label, phone, empresa_id)
select 'Outra ' || i, '55119999' || lpad(i::text, 5, '0'), 'f5030000-0000-4000-8000-000000000002'
  from generate_series(1, 10) i;
select set_config('request.jwt.claim.role', 'authenticated', true);
select set_config('request.jwt.claim.sub', 'f5020000-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f5020000-0000-4000-8000-000000000001"}', true);
select is(public.eva_clevel_alert_recipient_save(null, 'Desta 1', '5541988880001', true) ->> 'ok', 'true',
  '10 extras de outra empresa não bloqueiam o cadastro nesta');
select is((select empresa_id from private.eva_clevel_alert_recipients where phone = '5541988880001'),
  'f5030000-0000-4000-8000-000000000001'::uuid, 'o extra novo nasce na empresa dos alertas');
do $$ begin
  for i in 2..10 loop
    perform public.eva_clevel_alert_recipient_save(null, 'Desta ' || i, '55419888800' || lpad(i::text, 2, '0'), true);
  end loop;
end $$;
select is((select count(*)::int from private.eva_clevel_alert_recipients where empresa_id = 'f5030000-0000-4000-8000-000000000001'),
  10, 'a empresa chega a 10 extras');
select throws_ok($$select public.eva_clevel_alert_recipient_save(null, 'Desta 11', '5541988880011', true)$$, '22023',
  'Limite de 10 números.', 'o 11º extra da mesma empresa é recusado');
select ok(has_function_privilege('authenticated', 'public.eva_clevel_alert_recipient_save(uuid,text,text,boolean)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clevel_alert_recipient_save(uuid,text,text,boolean)', 'EXECUTE'),
  'recipient_save segue só para authenticated');

select * from finish();
rollback;
