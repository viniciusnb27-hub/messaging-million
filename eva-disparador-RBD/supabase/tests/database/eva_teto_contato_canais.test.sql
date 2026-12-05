-- Synthetic database contract only: no patient, provider, or production data.
-- Teto de contato proativo por pessoa (20261101140000): modo sombra, modo enforce, soma de
-- canais pelo lead e bounce/complaint de e-mail virando supressão no CRM.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- Superfície e padrões.
select ok(has_function_privilege('service_role','public.eva_contact_frequency_check(uuid,text,text)','execute')
  and not has_function_privilege('authenticated','public.eva_contact_frequency_check(uuid,text,text)','execute')
  and not has_function_privilege('anon','public.eva_contact_frequency_check(uuid,text,text)','execute'),
  'frequency check is service_role only');
select ok(has_function_privilege('service_role','public.eva_contact_proactive_record(uuid,text,text,text,boolean)','execute')
  and not has_function_privilege('authenticated','public.eva_contact_proactive_record(uuid,text,text,text,boolean)','execute')
  and not has_function_privilege('anon','public.eva_contact_proactive_record(uuid,text,text,text,boolean)','execute'),
  'proactive record is service_role only');
select ok(not has_function_privilege('authenticated','private.eva_contact_frequency_allowed(uuid,text,text,uuid[])','execute')
  and not has_function_privilege('anon','private.eva_contact_frequency_allowed(uuid,text,text,uuid[])','execute'),
  'core decision is not an API surface');
select ok((select relrowsecurity from pg_class where oid='private.eva_contact_proactive_log'::regclass)
  and (select relrowsecurity from pg_class where oid='private.eva_contact_frequency_settings'::regclass),
  'log and settings have RLS on');
select ok(not has_table_privilege('authenticated','private.eva_contact_proactive_log','select')
  and not has_table_privilege('anon','private.eva_contact_proactive_log','select')
  and not has_table_privilege('authenticated','private.eva_contact_frequency_settings','select'),
  'log and settings are not readable by signed-in users');
select is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.teto_contato_canais'),
  false,'flag eva.teto_contato_canais starts off');
select is((select column_default from information_schema.columns
  where table_schema='private' and table_name='eva_contact_frequency_settings' and column_name='max_per_day'),'1',
  'default is one proactive contact per day');
select is((select column_default from information_schema.columns
  where table_schema='private' and table_name='eva_contact_frequency_settings' and column_name='max_per_week'),'3',
  'default is three proactive contacts per week');
select is(private.eva_contact_destination_hash('whatsapp','(11) 99999-0001'),
  private.eva_whatsapp_destination_hash('5511999990001'),'whatsapp hash is the suppression hash');
select is(private.eva_contact_destination_hash('email',' Ana@Example.invalid '),
  encode(extensions.digest('ana@example.invalid','sha256'),'hex'),'email hash is sha256 of the lowercase email');
select is(private.eva_contact_destination_hash('whatsapp','123'),null,'invalid phone has no hash');

-- Fixtures sintéticas.
insert into public.crm_empresas(id,name,slug) values ('e1000000-0000-4000-8000-000000000001','Synthetic cap co','synthetic-cap-co');
insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('e1000000-0000-4000-8000-0000000000a1','authenticated','authenticated','cap.owner@example.invalid',now(),now());
insert into public.profiles(id,name,active) values ('e1000000-0000-4000-8000-0000000000a1','Synthetic owner',true);

-- Primeiro contato: liberado e sem marca.
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
select is(public.eva_contact_frequency_check('e1000000-0000-4000-8000-000000000001','whatsapp','5511999990001'),
  jsonb_build_object('allowed',true,'reason',null,'mode','shadow','wouldBlock',false,
    'dayCount',0,'weekCount',0,'retryAfterSeconds',null),
  'first proactive contact is allowed');
select is(public.eva_contact_proactive_record('e1000000-0000-4000-8000-000000000001','whatsapp','5511999990001','blast',false),
  true,'sent contact is recorded');
select is(public.eva_contact_proactive_record('e1000000-0000-4000-8000-000000000001','whatsapp','123','blast',false),
  false,'invalid destination is not recorded');

-- Modo sombra (flag desligada): bloquearia, mas libera.
select is(public.eva_contact_frequency_check('e1000000-0000-4000-8000-000000000001','whatsapp','5511999990001')->>'allowed',
  'true','shadow mode releases the second contact of the day');
select is(public.eva_contact_frequency_check('e1000000-0000-4000-8000-000000000001','whatsapp','5511999990001')->>'reason',
  'daily_limit','shadow mode reports the daily limit');
select is((public.eva_contact_frequency_check('e1000000-0000-4000-8000-000000000001','whatsapp','5511999990001')->>'wouldBlock')::boolean,
  true,'shadow mode marks wouldBlock');
reset role;

-- mode = enforce sem a flag: continua sombra.
insert into private.eva_contact_frequency_settings(empresa_id,mode) values ('e1000000-0000-4000-8000-000000000001','enforce');
select is(private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990001'),'whatsapp')->>'mode',
  'shadow','enforce setting without the flag stays in shadow');
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990001'),'whatsapp')->>'allowed')::boolean,
  true,'enforce setting without the flag still releases');

-- Flag ligada + enforce: bloqueia de fato.
insert into private.eva_feature_flag_overrides(empresa_id,flag_key,enabled)
  values ('e1000000-0000-4000-8000-000000000001','eva.teto_contato_canais',true);
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990001'),'whatsapp')->>'allowed')::boolean,
  false,'flag on and enforce blocks the second contact of the day');
select ok((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990001'),'whatsapp')->>'retryAfterSeconds')::integer between 60 and 86400,
  'daily block retries before the next day');
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990002'),'whatsapp')->>'allowed')::boolean,
  true,'another person is not affected');
select is(private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  'not-a-hash','whatsapp')->>'reason','invalid_destination','enforce refuses an invalid destination');
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  'not-a-hash','whatsapp')->>'allowed')::boolean,false,'enforce fails closed on an invalid destination');

-- Flag ligada + mode shadow: libera.
update private.eva_contact_frequency_settings set mode='shadow' where empresa_id='e1000000-0000-4000-8000-000000000001';
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990001'),'whatsapp')->>'allowed')::boolean,
  true,'flag on with shadow mode still releases');
update private.eva_contact_frequency_settings set mode='enforce' where empresa_id='e1000000-0000-4000-8000-000000000001';

-- Teto semanal: três envios nos últimos dias (nenhum hoje) bloqueiam o quarto.
insert into private.eva_contact_proactive_log(empresa_id,destination_hash,channel,source,sent_at)
select 'e1000000-0000-4000-8000-000000000001',private.eva_whatsapp_destination_hash('5511999990003'),'whatsapp','followup',
  now()-make_interval(days=>d)
from generate_series(2,4) d;
select is(private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990003'),'whatsapp')->>'reason',
  'weekly_limit','three contacts this week block the fourth');
insert into private.eva_contact_proactive_log(empresa_id,destination_hash,channel,source,sent_at)
values ('e1000000-0000-4000-8000-000000000001',private.eva_whatsapp_destination_hash('5511999990004'),'whatsapp','blast',now()-interval '8 days');
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990004'),'whatsapp')->>'allowed')::boolean,
  true,'contacts older than 7 days do not count');

-- Soma de canais: e-mail de hoje para o mesmo lead barra o WhatsApp.
insert into private.eva_contact_proactive_log(empresa_id,destination_hash,channel,source,lead_ids)
values ('e1000000-0000-4000-8000-000000000001',encode(extensions.digest('bia@example.invalid','sha256'),'hex'),
  'email','email_campaign',array['e1000000-0000-4000-8000-0000000000f1'::uuid]);
select is(private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990005'),'whatsapp',
  array['e1000000-0000-4000-8000-0000000000f1'::uuid])->>'reason',
  'daily_limit','an email today blocks a whatsapp to the same lead');
select is((private.eva_contact_frequency_allowed('e1000000-0000-4000-8000-000000000001',
  private.eva_whatsapp_destination_hash('5511999990005'),'whatsapp')->>'allowed')::boolean,
  true,'without the lead link the phone is a different person');

-- Bounce e complaint de e-mail viram supressão de e-mail no CRM; descadastro não muda aqui.
set local role service_role;
select set_config('request.jwt.claims','{"role":"service_role"}',true);
insert into public.email_suppressions(user_id,empresa_id,email,reason) values
 ('e1000000-0000-4000-8000-0000000000a1','e1000000-0000-4000-8000-000000000001','bounce@example.invalid','bounce'),
 ('e1000000-0000-4000-8000-0000000000a1','e1000000-0000-4000-8000-000000000001','spam@example.invalid','complaint'),
 ('e1000000-0000-4000-8000-0000000000a1','e1000000-0000-4000-8000-000000000001','manual@example.invalid','unsubscribe');
reset role;
select is((select count(*)::integer from public.crm_contact_suppressions
  where empresa_id='e1000000-0000-4000-8000-000000000001' and channel='email' and active
    and destination_hash=encode(extensions.digest('bounce@example.invalid','sha256'),'hex')
    and source='email_bounce'),1,'bounce becomes an email suppression in the CRM');
select is((select count(*)::integer from public.crm_contact_suppressions
  where empresa_id='e1000000-0000-4000-8000-000000000001' and channel='email' and active
    and destination_hash=encode(extensions.digest('spam@example.invalid','sha256'),'hex')
    and source='email_complaint'),1,'complaint becomes an email suppression in the CRM');
select is((select count(*)::integer from public.crm_contact_suppressions
  where empresa_id='e1000000-0000-4000-8000-000000000001'
    and destination_hash=encode(extensions.digest('manual@example.invalid','sha256'),'hex')),0,
  'unsubscribe is handled by its own flow, not by the trigger');

-- Fora do service_role, a checagem recusa.
set local role authenticated;
select set_config('request.jwt.claims','{"role":"authenticated"}',true);
select throws_ok($$select public.eva_contact_frequency_check('e1000000-0000-4000-8000-000000000001','whatsapp','5511999990001')$$,
  '42501',null,'signed-in users cannot call the frequency check');
reset role;

select * from finish();
rollback;
