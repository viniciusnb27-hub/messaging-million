-- Trem 50 / F50-J: "Sem atendente" no escopo da franquia. Quem é só da franquia vê apenas a mensagem
-- de número que é lead da fila da unidade dela; o que é da EVA (sem fila) e o que é de outra
-- franquia não aparece. Diretoria e quem não é da franquia (inclui o vendedor interno da Yatta)
-- seguem vendo tudo que o chip permite. O número é casado pelo canônico completo, não pelo final.
-- Tudo sintético e revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(14);

-- 01 Diretoria (dono) · 02 supervisora A (franchise_manager) · 03 vendedor A · 04 supervisor B
-- 05 vendedor sem franquia (empresa)
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f50a0000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f50a-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 5) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('f50a0000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Vend A','Sup B','Vend X'])[n],
  'f50a-user-' || n || '@example.test', true
from generate_series(1, 5) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('f50a0000-0000-0000-0000-000000000010', 'F50A Franquias', 'f50a-franquias', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f50a0000-0000-0000-0000-000000000010', ('f50a0000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 5) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('f50a0000-0000-0000-0000-000000000001', 'c_level'),
  ('f50a0000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f50a0000-0000-0000-0000-000000000003', 'seller'),
  ('f50a0000-0000-0000-0000-000000000004', 'franchise_manager'),
  ('f50a0000-0000-0000-0000-000000000005', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f50a0000-0000-0000-0000-000000000001', true, 'f50a0000-0000-0000-0000-000000000001', 'f50a pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f50a0000-0000-0000-0000-000000000301', 'F50A pipeline', 'f50a0000-0000-0000-0000-000000000001', 0,
  'f50a0000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('f50a0000-0000-0000-0000-000000000302', 'f50a0000-0000-0000-0000-000000000301', 'Novo', 0, 'slate',
  'f50a0000-0000-0000-0000-000000000010');

select set_config('request.jwt.claims', '{"sub":"f50a0000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select set_config('f50a.a', (public.eva_revenda_create('f50a0000-0000-0000-0000-000000000010', 'Franquia A', 'F50A-A',
  'f50a0000-0000-0000-0000-000000000002', 'f50a franquia A', 'f50a-create-a-01')->>'businessUnitId'), true);
select set_config('f50a.b', (public.eva_revenda_create('f50a0000-0000-0000-0000-000000000010', 'Franquia B', 'F50A-B',
  'f50a0000-0000-0000-0000-000000000004', 'f50a franquia B', 'f50a-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('f50a0000-0000-0000-0000-000000000010', current_setting('f50a.a')::uuid,
  'f50a0000-0000-0000-0000-000000000003', true, 'CLT', 'vendedor A entra', 'f50a-team-a-03');
select set_config('f50a.qa', (select q.id::text from public.crm_lead_intake_queues q
  join private.eva_business_units u on u.source_commercial_team_id = q.commercial_team_id
  where u.id = current_setting('f50a.a')::uuid and q.active), true);
select set_config('f50a.qb', (select q.id::text from public.crm_lead_intake_queues q
  join private.eva_business_units u on u.source_commercial_team_id = q.commercial_team_id
  where u.id = current_setting('f50a.b')::uuid and q.active), true);

insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
values ('f50a0000-0000-0000-0000-000000000301', 'f50a0000-0000-0000-0000-000000000003', 1,
  'f50a0000-0000-0000-0000-000000000010');

-- Lead da franquia A (fila A), lead da franquia B (fila B) e lead da EVA (sem fila).
select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  lifecycle_status, lead_queue_id) values
  ('f50a0000-0000-0000-0000-000000000401', 'f50a0000-0000-0000-0000-000000000010',
   'f50a0000-0000-0000-0000-000000000301', 'f50a0000-0000-0000-0000-000000000302', 'Lead A',
   '5541911110001', 'active', current_setting('f50a.qa')::uuid),
  ('f50a0000-0000-0000-0000-000000000402', 'f50a0000-0000-0000-0000-000000000010',
   'f50a0000-0000-0000-0000-000000000301', 'f50a0000-0000-0000-0000-000000000302', 'Lead B',
   '5541911110002', 'active', current_setting('f50a.qb')::uuid),
  ('f50a0000-0000-0000-0000-000000000403', 'f50a0000-0000-0000-0000-000000000010',
   'f50a0000-0000-0000-0000-000000000301', 'f50a0000-0000-0000-0000-000000000302', 'Lead EVA',
   '5541911110003', 'active', null);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  lifecycle_status, assigned_seller_id, claimed_from_queue_id, claimed_at) values
  ('f50a0000-0000-0000-0000-000000000404', 'f50a0000-0000-0000-0000-000000000010',
   'f50a0000-0000-0000-0000-000000000301', 'f50a0000-0000-0000-0000-000000000302', 'Lead do vendedor A',
   '5541911110004', 'active', 'f50a0000-0000-0000-0000-000000000003', current_setting('f50a.qa')::uuid, now());

-- 1. Flags nascem desligadas.
select is(
  (select array_agg(flag_key::text || ':' || enabled::text order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.franquia_telas_unificadas', 'eva.crm_funil_por_papel')),
  array['eva.crm_funil_por_papel:false', 'eva.franquia_telas_unificadas:false'],
  'as duas flags novas nascem desligadas'
);
select ok(not has_function_privilege('anon', 'private.eva_inbound_unrouted_visible(uuid,text)', 'execute'),
  'anon não executa a regra de escopo');
select ok(exists(select 1 from pg_policies where schemaname = 'public' and tablename = 'inbound_routing_conflicts'
    and policyname = 'Franquia só vê sem atendente do próprio escopo' and permissive = 'RESTRICTIVE'),
  'a regra é uma policy RESTRICTIVE na tabela');

-- Supervisora A (só franquia).
select set_config('request.jwt.claims', '{"sub":"f50a0000-0000-0000-0000-000000000002","role":"authenticated"}', true);
select ok(private.eva_inbound_unrouted_visible(gen_random_uuid(), '+55 (41) 91111-0001')
    and private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110004'),
  'supervisora A vê a mensagem de lead da fila da franquia dela');
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110003'),
  'supervisora A não vê a mensagem de lead da EVA (sem fila)');
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110002'),
  'supervisora A não vê a mensagem de lead de outra franquia');
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541900000000'),
  'supervisora A não vê número que não é lead dela');
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5511911110001')
    and not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5521911110004'),
  'mesmo final e DDD diferente não se cruzam (supervisora A)');

-- Vendedor A (membro da equipe, sem papel global de franquia).
select set_config('request.jwt.claims', '{"sub":"f50a0000-0000-0000-0000-000000000003","role":"authenticated"}', true);
select ok(private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110004'),
  'vendedor A vê o número do lead atribuído a ele');
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110001')
    and not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110003'),
  'vendedor A não vê lead sem dono da fila nem o da EVA');
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5521911110004'),
  'vendedor A não vê número de outro DDD com o mesmo final do lead dele');

-- Diretoria vê tudo (não é restringida).
select set_config('request.jwt.claims', '{"sub":"f50a0000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select ok(private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110003'),
  'Diretoria continua vendo o que é da EVA');

-- Vendedor X (vendedor da Yatta, sem franquia): fica como antes, a policy não restringe.
select set_config('request.jwt.claims', '{"sub":"f50a0000-0000-0000-0000-000000000005","role":"authenticated"}', true);
select ok(private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110003')
    and private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110001')
    and private.eva_inbound_unrouted_visible(gen_random_uuid(), ''),
  'vendedor sem franquia vê o mesmo que hoje (não é restringido)');

-- Sem login a regra nega.
select set_config('request.jwt.claims', '{}', true);
select ok(not private.eva_inbound_unrouted_visible(gen_random_uuid(), '5541911110001'),
  'sem sessão nada é visível');

select * from finish();
rollback;
