begin;

create extension if not exists pgtap with schema extensions;

select plan(10);

select has_function(
  'public',
  'record_cofre_campaign_state',
  array['text', 'uuid', 'text', 'text', 'text', 'text', 'text', 'jsonb'],
  'record_cofre_campaign_state is installed'
);

set local session_replication_role = replica;

insert into auth.users(id) values
  ('81000000-0000-0000-0000-000000000001'),
  ('81000000-0000-0000-0000-000000000002');

insert into public.profiles(id, name, email, active) values
  ('81000000-0000-0000-0000-000000000001', 'Cofre Auth Owner', 'cofre-owner@example.test', true),
  ('81000000-0000-0000-0000-000000000002', 'Cofre Auth Member', 'cofre-member@example.test', true);

insert into public.crm_empresas(id, name, slug, active) values
  ('81000000-0000-0000-0000-000000000010', 'Cofre Auth Test', 'cofre-auth-test', true);

insert into public.eva_product_catalog(product_key, name) values
  ('authorization-test', 'Authorization Test Product');

insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('81000000-0000-0000-0000-000000000010', '81000000-0000-0000-0000-000000000001', 'admin', true),
  ('81000000-0000-0000-0000-000000000010', '81000000-0000-0000-0000-000000000002', 'admin', true);

insert into public.agents(id, user_id, name, status) values
  ('82000000-0000-0000-0000-000000000001', '81000000-0000-0000-0000-000000000001', 'Cofre auth test agent', 'active');

insert into public.blast_campaigns(
  id, agent_id, user_id, name, status, total_contacts, interval_seconds,
  approval_status, send_window_start, send_window_end, send_weekdays,
  send_timezone, empresa_id, product_key
) values (
  '83000000-0000-0000-0000-000000000001',
  '82000000-0000-0000-0000-000000000001',
  '81000000-0000-0000-0000-000000000001',
  'Cofre auth test campaign',
  'pending',
  0,
  5,
  'draft',
  time '00:00:00',
  time '23:59:59.999999',
  array[1,2,3,4,5,6,7]::smallint[],
  'UTC',
  '81000000-0000-0000-0000-000000000010',
  'authorization-test'
);

set local session_replication_role = origin;

create function pg_temp.capture_attacker_sqlstate()
returns text
language plpgsql
as $$
begin
  perform public.record_cofre_campaign_state(
    'whatsapp',
    '83000000-0000-0000-0000-000000000001',
    'authorization-test',
    '12345678000199',
    'whatsapp',
    repeat('a', 64),
    'contacted',
    '{"source":"pgtap-attacker"}'::jsonb
  );
  return null;
exception
  when others then return sqlstate;
end;
$$;

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"81000000-0000-0000-0000-000000000002","role":"authenticated"}',
  true
);

select is(
  pg_temp.capture_attacker_sqlstate(),
  '42501'::text,
  'a same-tenant non-owner cannot record Cofre campaign state'
);

reset role;

select is(
  (select count(*)::integer from public.crm_company_refs
   where empresa_id = '81000000-0000-0000-0000-000000000010'
     and cnpj_digits = '12345678000199'),
  0,
  'the denied call creates no company reference'
);

select is(
  (select count(*)::integer from public.crm_company_product_contacts
   where last_campaign_id = '83000000-0000-0000-0000-000000000001'),
  0,
  'the denied call creates no product-contact row'
);

select is(
  (select count(*)::integer from public.crm_company_events
   where campaign_id = '83000000-0000-0000-0000-000000000001'),
  0,
  'the denied call creates no campaign event'
);

set local role authenticated;
select set_config(
  'request.jwt.claims',
  '{"sub":"81000000-0000-0000-0000-000000000001","role":"authenticated"}',
  true
);

select lives_ok(
  $$select public.record_cofre_campaign_state(
    'whatsapp',
    '83000000-0000-0000-0000-000000000001',
    'authorization-test',
    '12345678000199',
    'whatsapp',
    repeat('a', 64),
    'contacted',
    '{"source":"pgtap-owner"}'::jsonb
  )$$,
  'the campaign owner can record Cofre campaign state'
);

reset role;

select is(
  (select count(*)::integer from public.crm_company_product_contacts
   where last_campaign_id = '83000000-0000-0000-0000-000000000001'
     and cnpj_digits = '12345678000199'
     and product_key = 'authorization-test'
     and channel = 'whatsapp'
     and contact_key = repeat('a', 64)
     and lifecycle_state = 'contacted'),
  1,
  'the owner creates exactly one expected product-contact row'
);

select is(
  (select last_actor_user_id from public.crm_company_product_contacts
   where last_campaign_id = '83000000-0000-0000-0000-000000000001'
     and cnpj_digits = '12345678000199'
     and product_key = 'authorization-test'
     and channel = 'whatsapp'
     and contact_key = repeat('a', 64)),
  '81000000-0000-0000-0000-000000000001'::uuid,
  'the product-contact row records the owner as actor'
);

select is(
  (select count(*)::integer from public.crm_company_events
   where campaign_id = '83000000-0000-0000-0000-000000000001'
     and cnpj_digits = '12345678000199'
     and event_type = 'campaign_contacted'),
  1,
  'the owner creates exactly one lifecycle event'
);

select is(
  (select actor_user_id from public.crm_company_events
   where campaign_id = '83000000-0000-0000-0000-000000000001'
     and cnpj_digits = '12345678000199'
     and event_type = 'campaign_contacted'),
  '81000000-0000-0000-0000-000000000001'::uuid,
  'the lifecycle event records the owner as actor'
);

select * from finish();
rollback;
