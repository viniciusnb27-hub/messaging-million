begin;

create extension if not exists pgtap with schema extensions;

select plan(15);

select has_function(
  'private', 'eva_patient_self_registration_active_route',
  array[]::text[],
  'registration sender resolver remains a private helper'
);
select ok(
  not has_function_privilege('anon','private.eva_patient_self_registration_active_route()','execute')
  and not has_function_privilege('authenticated','private.eva_patient_self_registration_active_route()','execute')
  and not has_function_privilege('service_role','private.eva_patient_self_registration_active_route()','execute'),
  'registration sender resolver is not executable by API roles'
);

insert into auth.users(id,aud,role,phone,created_at,updated_at) values
 ('d9510000-0000-4000-8000-000000000001','authenticated','authenticated','5511999100001',now(),now()),
 ('d9510000-0000-4000-8000-000000000002','authenticated','authenticated','5511999100002',now(),now());

insert into public.crm_empresas(id,name,slug) values
 ('d9511000-0000-4000-8000-000000000001','Registration route tenant one','registration-route-one'),
 ('d9511000-0000-4000-8000-000000000002','Registration route tenant two','registration-route-two');

insert into public.eva_products(code,name,status,sales_enabled,billing_enabled)
values('MOBIMEDICAL','MobiMedical','active',true,true)
on conflict(code) do update set status='active';

insert into public.devices(id,user_id,name,instance_name,provider,status,api_url)
values
 ('d9512000-0000-4000-8000-000000000001','d9510000-0000-4000-8000-000000000001',
  'Registration sender one','registration-route-one','uazapi','connected','https://sender-one.invalid'),
 ('d9512000-0000-4000-8000-000000000002','d9510000-0000-4000-8000-000000000002',
  'Registration sender two','registration-route-two','uazapi','connected','https://sender-two.invalid');

-- Production only accepts agent owners with an active EVA profile
-- (private.crm_agent_company_access -> private.eva_profile_is_active).
insert into public.profiles(id,name,active) values
 ('d9510000-0000-4000-8000-000000000001','Registration owner one',true),
 ('d9510000-0000-4000-8000-000000000002','Registration owner two',true)
on conflict(id) do update set active=true;
-- Production requires an active company membership for every agent owner
-- (trigger crm_assign_agent_company).
insert into public.crm_empresa_members (empresa_id, user_id, role) values
  ('d9511000-0000-4000-8000-000000000001', 'd9510000-0000-4000-8000-000000000001', 'operator'),
  ('d9511000-0000-4000-8000-000000000002', 'd9510000-0000-4000-8000-000000000002', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id,user_id,empresa_id,name,type,status)
values
 ('d9513000-0000-4000-8000-000000000001','d9510000-0000-4000-8000-000000000001',
  'd9511000-0000-4000-8000-000000000001','Registration agent one','receptive','active'),
 ('d9513000-0000-4000-8000-000000000002','d9510000-0000-4000-8000-000000000002',
  'd9511000-0000-4000-8000-000000000002','Registration agent two','receptive','active');

-- Production checks the device company assignment when the agent binding is
-- written (trigger assert_agent_device_tenant_integrity), so assign first.
insert into public.device_empresa_assignments(device_id,empresa_id) values
 ('d9512000-0000-4000-8000-000000000001','d9511000-0000-4000-8000-000000000001'),
 ('d9512000-0000-4000-8000-000000000002','d9511000-0000-4000-8000-000000000002');

insert into public.agent_devices(agent_id,device_id,lifecycle) values
 ('d9513000-0000-4000-8000-000000000001','d9512000-0000-4000-8000-000000000001','active'),
 ('d9513000-0000-4000-8000-000000000002','d9512000-0000-4000-8000-000000000002','active');

insert into public.eva_clinic_product_config(
  empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode
)
select 'd9511000-0000-4000-8000-000000000001',id,'MOBIMEDICAL',
       'd9513000-0000-4000-8000-000000000001','https://clinic-one.invalid',false,'SHADOW'
  from public.eva_products where code='MOBIMEDICAL';

select is(
  (select count(*)::integer from private.eva_patient_self_registration_active_route()),
  1,
  'unique scoped WhatsApp sender resolves while clinical config is disabled and SHADOW'
);
select ok(
  exists(
    select 1 from private.eva_patient_self_registration_active_route() route
     where route.empresa_id='d9511000-0000-4000-8000-000000000001'
       and route.agent_id='d9513000-0000-4000-8000-000000000001'
       and route.device_id='d9512000-0000-4000-8000-000000000001'
       and route.provider='uazapi'
  ),
  'resolved sender preserves the expected tenant, agent, device, and provider scope'
);
select ok(
  (select not enabled and effect_mode='SHADOW'
     from public.eva_clinic_product_config
    where empresa_id='d9511000-0000-4000-8000-000000000001'
      and provider_key='MOBIMEDICAL'),
  'resolving the independent signup sender does not enable clinical effects'
);

insert into public.eva_clinic_product_config(
  empresa_id,product_id,provider_key,default_agent_id,base_url,enabled,effect_mode
)
select 'd9511000-0000-4000-8000-000000000002',id,'MOBIMEDICAL',
       'd9513000-0000-4000-8000-000000000002','https://clinic-two.invalid',false,'OFF'
  from public.eva_products where code='MOBIMEDICAL';
select is(
  (select count(*)::integer from private.eva_patient_self_registration_active_route()),
  0,
  'ambiguous eligible senders fail closed instead of choosing a tenant'
);
delete from public.eva_clinic_product_config
 where empresa_id='d9511000-0000-4000-8000-000000000002' and provider_key='MOBIMEDICAL';

update public.agents set status='inactive' where id='d9513000-0000-4000-8000-000000000001';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'inactive sender agent is not eligible');
update public.agents set status='active' where id='d9513000-0000-4000-8000-000000000001';

update public.eva_products set status='suspended' where code='MOBIMEDICAL';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'inactive MobiMedical product is not eligible');
update public.eva_products set status='active' where code='MOBIMEDICAL';

update public.devices set status='disconnected' where id='d9512000-0000-4000-8000-000000000001';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'disconnected sender device is not eligible');
update public.devices set status='connected' where id='d9512000-0000-4000-8000-000000000001';

update public.devices set provider='evolution' where id='d9512000-0000-4000-8000-000000000001';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'non-Uazapi sender device is not eligible');
update public.devices set provider='uazapi' where id='d9512000-0000-4000-8000-000000000001';

update public.eva_clinic_product_config set provider_key='OTHER'
 where empresa_id='d9511000-0000-4000-8000-000000000001' and provider_key='MOBIMEDICAL';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'non-MobiMedical product config is not eligible');
update public.eva_clinic_product_config set provider_key='MOBIMEDICAL'
 where empresa_id='d9511000-0000-4000-8000-000000000001' and provider_key='OTHER';

-- Production refuses to release an assignment still used by an active binding
-- (trigger protect_device_assignment_tenant_integrity). Bypass triggers only to
-- simulate a legacy pre-trigger row and prove the route reader still fails closed.
set local session_replication_role = replica;
update public.device_empresa_assignments
   set released_at=now()+interval '1 second'
 where device_id='d9512000-0000-4000-8000-000000000001';
set local session_replication_role = origin;
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'released tenant assignment removes the sender route');
update public.device_empresa_assignments set released_at=null
 where device_id='d9512000-0000-4000-8000-000000000001';

update public.agent_devices set lifecycle='draining'
 where agent_id='d9513000-0000-4000-8000-000000000001'
   and device_id='d9512000-0000-4000-8000-000000000001';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'draining agent-device binding removes the sender route');
update public.agent_devices set lifecycle='active'
 where agent_id='d9513000-0000-4000-8000-000000000001'
   and device_id='d9512000-0000-4000-8000-000000000001';

update public.eva_clinic_product_config set default_agent_id='d9513000-0000-4000-8000-000000000002'
 where empresa_id='d9511000-0000-4000-8000-000000000001' and provider_key='MOBIMEDICAL';
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'agent belonging to another tenant cannot supply the sender route');
update public.eva_clinic_product_config set default_agent_id='d9513000-0000-4000-8000-000000000001'
 where empresa_id='d9511000-0000-4000-8000-000000000001' and provider_key='MOBIMEDICAL';

-- Same legacy-row simulation: production refuses to move an assignment that an
-- active binding of the old tenant still uses.
set local session_replication_role = replica;
update public.device_empresa_assignments set empresa_id='d9511000-0000-4000-8000-000000000002'
 where device_id='d9512000-0000-4000-8000-000000000001';
set local session_replication_role = origin;
select is((select count(*)::integer from private.eva_patient_self_registration_active_route()),0,
  'device assignment to another tenant cannot supply the sender route');

select * from finish();
rollback;
