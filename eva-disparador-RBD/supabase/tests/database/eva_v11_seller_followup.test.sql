begin;
create extension if not exists pgtap with schema extensions;
select plan(11);

set local session_replication_role = replica;

insert into auth.users(id) values
('00000000-0000-0000-0000-000000001002'),
('00000000-0000-0000-0000-000000001003');

insert into public.crm_empresas(id,name,slug,active) values
('00000000-0000-0000-0000-000000001001','Seller Follow-up Test','seller-followup-test',true);

insert into public.crm_empresa_members(empresa_id,user_id,role,active) values
('00000000-0000-0000-0000-000000001001','00000000-0000-0000-0000-000000001002','seller',true),
('00000000-0000-0000-0000-000000001001','00000000-0000-0000-0000-000000001003','seller',true);

insert into public.user_roles(user_id,role) values
('00000000-0000-0000-0000-000000001002','seller'::public.app_role),
('00000000-0000-0000-0000-000000001003','seller'::public.app_role);

insert into public.pipelines(id,name,owner_id,position,empresa_id) values
('00000000-0000-0000-0000-000000001010','Seller Follow-up Pipeline','00000000-0000-0000-0000-000000001002',0,'00000000-0000-0000-0000-000000001001');

insert into public.pipeline_sellers(pipeline_id,seller_id,position,empresa_id) values
('00000000-0000-0000-0000-000000001010','00000000-0000-0000-0000-000000001002',0,'00000000-0000-0000-0000-000000001001');

insert into public.pipeline_stages(id,pipeline_id,name,position,color,empresa_id) values
('00000000-0000-0000-0000-000000001011','00000000-0000-0000-0000-000000001010','Novo',0,'#64748b','00000000-0000-0000-0000-000000001001');

insert into public.crm_leads(
  id,empresa_id,pipeline_id,stage_id,contact_name,assigned_seller_id,lifecycle_status,next_action_at
) values (
  '00000000-0000-0000-0000-000000001020',
  '00000000-0000-0000-0000-000000001001',
  '00000000-0000-0000-0000-000000001010',
  '00000000-0000-0000-0000-000000001011',
  'Lead Follow-up Test',
  '00000000-0000-0000-0000-000000001002',
  'active',
  null
);

set local session_replication_role = origin;
select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000001002',true);

select ok(
  'sales.followup.manage' = any(private.eva_effective_capabilities(
    '00000000-0000-0000-0000-000000001001',
    '00000000-0000-0000-0000-000000001002'
  )),
  'seller role receives narrow follow-up capability'
);

select is(
  (public.eva_seller_set_next_action(
    '00000000-0000-0000-0000-000000001001',
    '00000000-0000-0000-0000-000000001020',
    now() + interval '1 day',
    'retorno combinado'
  )->>'changed')::boolean,
  true,
  'seller can schedule next action for own active lead'
);

select ok(
  (select next_action_at > now() from public.crm_leads where id='00000000-0000-0000-0000-000000001020'),
  'next action is persisted on canonical crm_leads row'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000001020'
     and action='lead_next_action_updated'),
  1,
  'follow-up change creates one canonical lead audit event'
);

select is(
  (select source from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000001020'
     and action='lead_next_action_updated'
   order by created_at desc limit 1),
  'eva_v11',
  'follow-up audit identifies EVA V11 as source'
);

select is(
  (public.eva_seller_set_next_action(
    '00000000-0000-0000-0000-000000001001',
    '00000000-0000-0000-0000-000000001020',
    (select next_action_at from public.crm_leads where id='00000000-0000-0000-0000-000000001020'),
    'mesmo horario'
  )->>'changed')::boolean,
  false,
  'same next action is an idempotent no-op'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000001020'
     and action='lead_next_action_updated'),
  1,
  'idempotent no-op does not duplicate audit events'
);

select throws_ok(
  $$select public.eva_seller_set_next_action(
    '00000000-0000-0000-0000-000000001001',
    '00000000-0000-0000-0000-000000001020',
    now() - interval '1 hour',
    'horario invalido'
  )$$,
  '22023',
  'Proxima acao nao pode ser agendada no passado',
  'past follow-up schedule is rejected'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000001003',true);
select throws_ok(
  $$select public.eva_seller_set_next_action(
    '00000000-0000-0000-0000-000000001001',
    '00000000-0000-0000-0000-000000001020',
    now() + interval '2 days',
    'tentativa fora da carteira'
  )$$,
  '42501',
  'Lead nao encontrado ou fora da sua carteira ativa',
  'seller cannot change another seller lead'
);

select set_config('request.jwt.claim.sub','00000000-0000-0000-0000-000000001002',true);
select is(
  (public.eva_seller_set_next_action(
    '00000000-0000-0000-0000-000000001001',
    '00000000-0000-0000-0000-000000001020',
    null,
    'follow-up concluido'
  )->>'changed')::boolean,
  true,
  'seller can clear own next action'
);

select is(
  (select count(*)::integer from public.crm_lead_audit_events
   where lead_id='00000000-0000-0000-0000-000000001020'
     and action='lead_next_action_updated'),
  2,
  'clearing follow-up creates a second canonical audit event'
);

select * from finish();
rollback;
