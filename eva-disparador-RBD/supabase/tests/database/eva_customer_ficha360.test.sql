-- Synthetic database contract only: no patient, provider, or production data.
-- Ficha 360 (20261025130000): INVOKER RPCs that join lead, contract, installments,
-- conversations of any chip and ledger events into one timeline. RLS decides what
-- the caller sees; no message text or chip number leaves the function.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select ok((select bool_and(not p.prosecdef) from pg_proc p where p.oid in (
    'public.eva_customer_ficha360(uuid,uuid,integer)'::regprocedure,
    'public.eva_customer_ficha360_compact(uuid,uuid)'::regprocedure)),
  'both ficha 360 functions are SECURITY INVOKER');
select ok(has_function_privilege('authenticated','public.eva_customer_ficha360(uuid,uuid,integer)','execute')
  and has_function_privilege('service_role','public.eva_customer_ficha360_compact(uuid,uuid)','execute')
  and not has_function_privilege('anon','public.eva_customer_ficha360(uuid,uuid,integer)','execute')
  and not has_function_privilege('anon','public.eva_customer_ficha360_compact(uuid,uuid)','execute'),
  'signed-in and service role only; anon has no access');

insert into auth.users(id,aud,role,email,created_at,updated_at) values
 ('f4010000-0000-4000-8000-000000000001','authenticated','authenticated','owner.f360@example.invalid',now(),now()),
 ('f4010000-0000-4000-8000-000000000002','authenticated','authenticated','outsider.f360@example.invalid',now(),now());
insert into public.profiles(id,name,active) values
 ('f4010000-0000-4000-8000-000000000001','Synthetic owner',true),
 ('f4010000-0000-4000-8000-000000000002','Synthetic outsider',true) on conflict(id) do update set active=true;
insert into public.user_roles(user_id,role) values
 ('f4010000-0000-4000-8000-000000000001','c_level'),('f4010000-0000-4000-8000-000000000002','seller') on conflict do nothing;
insert into private.eva_c_level_owner(singleton,user_id,appointed_by,appointment_reason)
 values(true,'f4010000-0000-4000-8000-000000000001','f4010000-0000-4000-8000-000000000001','Synthetic ficha 360 certification; rollback')
 on conflict(singleton) do update set user_id=excluded.user_id,appointed_by=excluded.appointed_by,appointment_reason=excluded.appointment_reason;
insert into public.eva_identity_profiles(user_id,display_name,email,phone,cpf_digits,eva_role,status,identity_source) values
 ('f4010000-0000-4000-8000-000000000001','Synthetic owner','owner.f360@example.invalid',null,null,'c_level','active','supabase'),
 ('f4010000-0000-4000-8000-000000000002','Synthetic outsider','outsider.f360@example.invalid','5511999004002',null,'seller','active','supabase');
insert into public.crm_empresas(id,name,slug,active) values
 ('f4020000-0000-4000-8000-000000000001','Ficha A','ficha-a',true),
 ('f4020000-0000-4000-8000-000000000002','Ficha B','ficha-b',true);
insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
 ('f4020000-0000-4000-8000-000000000001','f4010000-0000-4000-8000-000000000001','admin',true),
 ('f4020000-0000-4000-8000-000000000002','f4010000-0000-4000-8000-000000000002','admin',true);
insert into public.agents(id,user_id,empresa_id,name,type,status)
 values ('f4030000-0000-4000-8000-000000000001','f4010000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001','Synthetic agent','receptive','active');
insert into public.pipelines(id,name,owner_id,empresa_id) values
 ('f4040000-0000-4000-8000-000000000001','Synthetic A','f4010000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001'),
 ('f4040000-0000-4000-8000-000000000002','Synthetic B','f4010000-0000-4000-8000-000000000002','f4020000-0000-4000-8000-000000000002');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
 ('f4050000-0000-4000-8000-000000000001','f4040000-0000-4000-8000-000000000001','Synthetic','f4020000-0000-4000-8000-000000000001'),
 ('f4050000-0000-4000-8000-000000000002','f4040000-0000-4000-8000-000000000002','Synthetic','f4020000-0000-4000-8000-000000000002');
insert into public.crm_leads(id,empresa_id,pipeline_id,stage_id,contact_name,contact_number) values
 ('f4060000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001','f4040000-0000-4000-8000-000000000001','f4050000-0000-4000-8000-000000000001','Synthetic client','5511999004001'),
 ('f4060000-0000-4000-8000-000000000002','f4020000-0000-4000-8000-000000000002','f4040000-0000-4000-8000-000000000002','f4050000-0000-4000-8000-000000000002','Other tenant client','5511999004099');
insert into public.crm_lead_identities(empresa_id,lead_id,kind,canonical_value,display_value) values
 ('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001','phone','5511999004001','+55 11 99900-4001')
 on conflict do nothing;

-- Conversation found through the phone identity, whatever the chip.
insert into public.conversations(id,agent_id,empresa_id,contact_number,contact_name,last_message_at)
 values ('f4070000-0000-4000-8000-000000000001','f4030000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001','5511999004001','Synthetic client',now());
insert into public.eva_finance_customers(id,empresa_id,person_kind,legal_name,document,phone,source_lead_id)
 values ('f4080000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001','person','Synthetic client',null,'5511999004001','f4060000-0000-4000-8000-000000000001');
insert into public.eva_finance_contracts(id,empresa_id,customer_id,source_lead_id,contract_number,status,gross_amount_cents)
 values ('f4090000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001','f4080000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001','F360-1','active',3990);
insert into public.eva_finance_installments(id,empresa_id,contract_id,installment_number,due_date,amount_cents,status,external_charge_id)
 values ('f40a0000-0000-4000-8000-000000000001','f4020000-0000-4000-8000-000000000001','f4090000-0000-4000-8000-000000000001',1,current_date-3,3990,'pending','pay_synthetic_secret_ref');
insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type)
 values ('f4020000-0000-4000-8000-000000000001','crm.lead','f4060000-0000-4000-8000-000000000001','crm.lead.synthetic-event');

-- Owner of tenant A.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f4010000-0000-4000-8000-000000000001"}',true);
set local role authenticated;
create temp table f360 on commit drop as
  select public.eva_customer_ficha360('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001') as j;
grant select on f360 to authenticated;
select is((select j #>> '{customer,name}' from f360),'Synthetic client','customer name');
select is((select (j #>> '{summary,contracts}')::int from f360),1,'one contract');
select is((select (j #>> '{summary,overdueInstallments}')::int from f360),1,'pending installment past due counts as overdue');
select is((select (j #>> '{summary,conversations}')::int from f360),1,'conversation found by phone identity');
select ok((select exists(select 1 from jsonb_array_elements(j->'timeline') t where t->>'kind'='event' and t->>'title'='crm.lead.synthetic-event') from f360),
  'ledger event is on the timeline');
select ok((select exists(select 1 from jsonb_array_elements(j->'timeline') t where t->>'kind'='installment') from f360),
  'installment is on the timeline');
select ok((select position('pay_synthetic_secret_ref' in j::text)=0 from f360),'the provider charge id never leaves');
select ok((public.eva_customer_ficha360_compact('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001')->>'parcelas_atrasadas')::int=1,
  'compact version reports overdue installments');
select ok(length(public.eva_customer_ficha360_compact('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001')::text)<1500,
  'compact version stays small');
-- Lead of another tenant, and a wrong tenant for an existing lead: denied.
select throws_ok($$select public.eva_customer_ficha360('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000002')$$,
  '42501',null,'lead of another tenant is denied');
select throws_ok($$select public.eva_customer_ficha360('f4020000-0000-4000-8000-000000000002','f4060000-0000-4000-8000-000000000001')$$,
  '42501',null,'right lead with the wrong tenant is denied');
reset role;

-- A member of tenant B cannot read tenant A.
select set_config('request.jwt.claims','{"role":"authenticated","sub":"f4010000-0000-4000-8000-000000000002"}',true);
set local role authenticated;
select throws_ok($$select public.eva_customer_ficha360('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001')$$,
  '42501',null,'outsider cannot read the ficha');
reset role;

-- Anonymous callers have no execute grant.
set local role anon;
select throws_ok($$select public.eva_customer_ficha360('f4020000-0000-4000-8000-000000000001','f4060000-0000-4000-8000-000000000001')$$,
  '42501',null,'anon is denied');
reset role;

select * from finish();
rollback;
