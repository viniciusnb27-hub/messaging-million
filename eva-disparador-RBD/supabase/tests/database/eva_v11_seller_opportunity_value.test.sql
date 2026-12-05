begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

set local session_replication_role = replica;

insert into auth.users(id) values
('00000000-0000-0000-0000-000000002002'),
('00000000-0000-0000-0000-000000002003');

insert into public.crm_empresas(id,name,slug,active) values
('00000000-0000-0000-0000-000000002001','Seller Opportunity Test','seller-opportunity-test',true);

insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
('00000000-0000-0000-0000-000000002001','00000000-0000-0000-0000-000000002002','seller',true),
('00000000-0000-0000-0000-000000002001','00000000-0000-0000-0000-000000002003','seller',true);

insert into public.user_roles(user_id,role) values
('00000000-0000-0000-0000-000000002002','seller'::public.app_role),
('00000000-0000-0000-0000-000000002003','seller'::public.app_role);

insert into public.pipelines(id,name,owner_id,position,empresa_id) values
('00000000-0000-0000-0000-000000002010','Seller Opportunity Pipeline','00000000-0000-0000-0000-000000002002',0,'00000000-0000-0000-0000-000000002001');

insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
('00000000-0000-0000-0000-000000002010','00000000-0000-0000-0000-000000002002',0,'00000000-0000-0000-0000-000000002001');

insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id) values
('00000000-0000-0000-0000-000000002011','00000000-0000-0000-0000-000000002010','Proposta',0,'#2563eb','00000000-0000-0000-0000-000000002001');

insert into public.crm_leads(
  id,empresa_id,pipeline_id,stage_id,contact_name,assigned_seller_id,lifecycle_status,value
) values (
  '00000000-0000-0000-0000-000000002020',
  '00000000-0000-0000-0000-000000002001',
  '00000000-0000-0000-0000-000000002010',
  '00000000-0000-0000-0000-000000002011',
  'Lead Opportunity Test',
  '00000000-0000-0000-0000-000000002002',
  'active',
  null
);

set local session_replication_role = origin;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000002002',true);

select ok(
  'sales.proposal.manage' = any(private.eva_effective_capabilities(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002002'
  )),
  'seller role receives proposal management capability'
);

select is(
  (public.eva_seller_set_opportunity_value(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002020',
    1234.567
  )->>'changed')::boolean,
  true,
  'seller can set opportunity value for own active lead'
);

select is(
  (select value from public.crm_leads where id='00000000-0000-0000-0000-000000002020'),
  1234.57::numeric,
  'opportunity value is normalized to two decimal places on canonical lead'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000002020'
     and action='lead_updated'),
  1,
  'opportunity value change creates one canonical CRM audit event'
);

select is(
  (select source from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000002020'
     and action='lead_updated'
   order by created_at desc limit 1),
  'crm',
  'opportunity value reuses the canonical CRM audit source'
);

select is(
  (select (metadata->>'to_value')::numeric from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000002020'
     and action='lead_updated'
   order by created_at desc limit 1),
  1234.57::numeric,
  'canonical CRM audit stores the normalized new value'
);

select is(
  (public.eva_seller_set_opportunity_value(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002020',
    1234.57
  )->>'changed')::boolean,
  false,
  'same normalized opportunity value is an idempotent no-op'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000002020'
     and action='lead_updated'),
  1,
  'idempotent value update does not duplicate audit events'
);

select throws_ok(
  $$select public.eva_seller_set_opportunity_value(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002020',
    -1
  )$$,
  '22023',
  'Valor comercial nao pode ser negativo',
  'negative opportunity value is rejected'
);

select throws_ok(
  $$select public.eva_seller_set_opportunity_value(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002020',
    'NaN'::numeric
  )$$,
  '22023',
  'Valor comercial invalido',
  'non-finite opportunity value is rejected'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000002003',true);
select throws_ok(
  $$select public.eva_seller_set_opportunity_value(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002020',
    2500
  )$$,
  '42501',
  'Lead nao encontrado ou fora da sua carteira ativa',
  'seller cannot change another seller opportunity value'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000002002',true);
select is(
  (public.eva_seller_set_opportunity_value(
    '00000000-0000-0000-0000-000000002001',
    '00000000-0000-0000-0000-000000002020',
    null
  )->>'changed')::boolean,
  true,
  'seller can clear own opportunity value'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000002020'
     and action='lead_updated'),
  2,
  'clearing opportunity value creates a second canonical CRM audit event'
);

select * from finish();
rollback;
