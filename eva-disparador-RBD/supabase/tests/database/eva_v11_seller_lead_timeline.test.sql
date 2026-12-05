begin;
create extension if not exists pgtap with schema extensions;
select plan(8);

set local session_replication_role = replica;

insert into auth.users(id) values
('00000000-0000-0000-0000-000000004002'),
('00000000-0000-0000-0000-000000004003');

insert into public.crm_empresas(id,name,slug,active) values
('00000000-0000-0000-0000-000000004001','Seller Timeline Test','seller-timeline-test',true);

insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
('00000000-0000-0000-0000-000000004001','00000000-0000-0000-0000-000000004002','seller',true),
('00000000-0000-0000-0000-000000004001','00000000-0000-0000-0000-000000004003','seller',true);

insert into public.user_roles(user_id,role) values
('00000000-0000-0000-0000-000000004002','seller'::public.app_role),
('00000000-0000-0000-0000-000000004003','seller'::public.app_role);

insert into public.pipelines(id,name,owner_id,position,empresa_id) values
('00000000-0000-0000-0000-000000004010','Seller Timeline Pipeline','00000000-0000-0000-0000-000000004002',0,'00000000-0000-0000-0000-000000004001');

insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
('00000000-0000-0000-0000-000000004010','00000000-0000-0000-0000-000000004002',0,'00000000-0000-0000-0000-000000004001');

insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id) values
('00000000-0000-0000-0000-000000004011','00000000-0000-0000-0000-000000004010','Novo',0,'#64748b','00000000-0000-0000-0000-000000004001');

insert into public.crm_leads(
  id,empresa_id,pipeline_id,stage_id,contact_name,assigned_seller_id,lifecycle_status,value
) values (
  '00000000-0000-0000-0000-000000004020',
  '00000000-0000-0000-0000-000000004001',
  '00000000-0000-0000-0000-000000004010',
  '00000000-0000-0000-0000-000000004011',
  'Lead Timeline Test',
  '00000000-0000-0000-0000-000000004002',
  'active',
  1000
);

insert into public.crm_lead_audit_events(
  id,empresa_id,lead_id,actor_user_id,source,action,metadata,created_at
) values
(
  '00000000-0000-0000-0000-000000004101',
  '00000000-0000-0000-0000-000000004001',
  '00000000-0000-0000-0000-000000004020',
  '00000000-0000-0000-0000-000000004002',
  'crm','lead_updated',
  jsonb_build_object('from_value',900,'to_value',1000),
  now() - interval '2 minutes'
),
(
  '00000000-0000-0000-0000-000000004102',
  '00000000-0000-0000-0000-000000004001',
  '00000000-0000-0000-0000-000000004020',
  '00000000-0000-0000-0000-000000004002',
  'eva_v11','lead_next_action_updated',
  jsonb_build_object('next_action_at', now() + interval '1 day'),
  now() - interval '1 minute'
);

set local session_replication_role = origin;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000004002',true);

select is(
  public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    30
  )->>'contactName',
  'Lead Timeline Test',
  'seller can read timeline for own lead'
);

select is(
  jsonb_array_length(public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    30
  )->'items'),
  2,
  'timeline returns canonical audit events'
);

select is(
  public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    30
  )->'items'->0->>'action',
  'lead_next_action_updated',
  'timeline is ordered newest first'
);

select is(
  public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    1
  )->'items'->0->>'source',
  'eva_v11',
  'timeline preserves source attribution'
);

select is(
  jsonb_array_length(public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    1
  )->'items'),
  1,
  'timeline respects requested limit'
);

select ok(
  (public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    30
  )->'items'->1->'metadata'->>'to_value')::numeric = 1000,
  'timeline preserves canonical CRM metadata'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000004003',true);
select throws_ok(
  $$select public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    30
  )$$,
  '42501',
  'Lead nao encontrado ou fora da sua carteira',
  'seller cannot read another seller lead timeline'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000004002',true);
select is(
  jsonb_typeof(public.eva_seller_lead_timeline(
    '00000000-0000-0000-0000-000000004001',
    '00000000-0000-0000-0000-000000004020',
    30
  )->'items'),
  'array',
  'timeline payload remains a stable array contract'
);

select * from finish();
rollback;
