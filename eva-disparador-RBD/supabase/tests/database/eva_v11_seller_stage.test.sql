begin;
create extension if not exists pgtap with schema extensions;
select plan(13);

set local session_replication_role = replica;

insert into auth.users(id) values
('00000000-0000-0000-0000-000000003002'),
('00000000-0000-0000-0000-000000003003');

insert into public.crm_empresas(id,name,slug,active) values
('00000000-0000-0000-0000-000000003001','Seller Stage Test','seller-stage-test',true);

insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
('00000000-0000-0000-0000-000000003001','00000000-0000-0000-0000-000000003002','seller',true),
('00000000-0000-0000-0000-000000003001','00000000-0000-0000-0000-000000003003','seller',true);

insert into public.user_roles(user_id,role) values
('00000000-0000-0000-0000-000000003002','seller'::public.app_role),
('00000000-0000-0000-0000-000000003003','seller'::public.app_role);

insert into public.pipelines(id,name,owner_id,position,empresa_id) values
('00000000-0000-0000-0000-000000003010','Seller Stage Pipeline A','00000000-0000-0000-0000-000000003002',0,'00000000-0000-0000-0000-000000003001'),
('00000000-0000-0000-0000-000000003020','Seller Stage Pipeline B','00000000-0000-0000-0000-000000003002',1,'00000000-0000-0000-0000-000000003001');

insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
('00000000-0000-0000-0000-000000003010','00000000-0000-0000-0000-000000003002',0,'00000000-0000-0000-0000-000000003001');

insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id) values
('00000000-0000-0000-0000-000000003011','00000000-0000-0000-0000-000000003010','Novo',0,'#64748b','00000000-0000-0000-0000-000000003001'),
('00000000-0000-0000-0000-000000003012','00000000-0000-0000-0000-000000003010','Proposta',1,'#2563eb','00000000-0000-0000-0000-000000003001'),
('00000000-0000-0000-0000-000000003021','00000000-0000-0000-0000-000000003020','Outro Pipeline',0,'#ef4444','00000000-0000-0000-0000-000000003001');

insert into public.crm_leads(
  id,empresa_id,pipeline_id,stage_id,contact_name,assigned_seller_id,lifecycle_status
) values (
  '00000000-0000-0000-0000-000000003030',
  '00000000-0000-0000-0000-000000003001',
  '00000000-0000-0000-0000-000000003010',
  '00000000-0000-0000-0000-000000003011',
  'Lead Stage Test',
  '00000000-0000-0000-0000-000000003002',
  'active'
);

set local session_replication_role = origin;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000003002',true);

select ok(
  'sales.pipeline.manage' = any(private.eva_effective_capabilities(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003002'
  )),
  'seller role receives narrow pipeline management capability'
);

select is(
  public.eva_seller_stage_options(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030'
  )->>'currentStageId',
  '00000000-0000-0000-0000-000000003011',
  'stage options expose the current stage for own active lead'
);

select is(
  jsonb_array_length(public.eva_seller_stage_options(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030'
  )->'stages'),
  2,
  'stage options expose only stages from the same pipeline'
);

select is(
  public.eva_seller_stage_options(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030'
  )->'stages'->0->>'id',
  '00000000-0000-0000-0000-000000003011',
  'stage options preserve pipeline position order'
);

select is(
  (public.eva_seller_set_stage(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030',
    '00000000-0000-0000-0000-000000003012'
  )->>'changed')::boolean,
  true,
  'seller can move own active lead within the same pipeline'
);

select is(
  (select stage_id from public.crm_leads where id='00000000-0000-0000-0000-000000003030'),
  '00000000-0000-0000-0000-000000003012'::uuid,
  'stage transition persists on canonical crm_leads row'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000003030'
     and action='lead_updated'),
  1,
  'stage transition creates one canonical CRM audit event'
);

select is(
  (select source from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000003030'
     and action='lead_updated'
   order by created_at desc limit 1),
  'crm',
  'stage transition reuses canonical CRM audit source'
);

select is(
  (select metadata->>'to_stage_id' from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000003030'
     and action='lead_updated'
   order by created_at desc limit 1),
  '00000000-0000-0000-0000-000000003012',
  'canonical CRM audit stores the target stage'
);

select is(
  (public.eva_seller_set_stage(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030',
    '00000000-0000-0000-0000-000000003012'
  )->>'changed')::boolean,
  false,
  'same stage is an idempotent no-op'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000003030'
     and action='lead_updated'),
  1,
  'idempotent stage transition does not duplicate audit events'
);

select throws_ok(
  $$select public.eva_seller_set_stage(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030',
    '00000000-0000-0000-0000-000000003021'
  )$$,
  '22023',
  'Etapa nao pertence ao pipeline da oportunidade',
  'seller cannot move lead to a stage from another pipeline'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000003003',true);
select throws_ok(
  $$select public.eva_seller_set_stage(
    '00000000-0000-0000-0000-000000003001',
    '00000000-0000-0000-0000-000000003030',
    '00000000-0000-0000-0000-000000003011'
  )$$,
  '42501',
  'Lead nao encontrado ou fora da sua carteira ativa',
  'seller cannot move another seller lead'
);

select * from finish();
rollback;
