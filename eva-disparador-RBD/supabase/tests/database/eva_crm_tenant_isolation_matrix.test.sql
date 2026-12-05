-- Synthetic multi-tenant matrix for the CRM (teste total do CRM, 18/10/2026).
-- A member of empresa A must never read or change CRM rows of empresa B through the API
-- (RLS crm_tenant_isolation + messages through conversations). No message, provider,
-- finance or clinic effect; everything rolls back.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('13000000-0000-4000-8000-00000000000a', 'tenant-a-seller@example.invalid'),
  ('13000000-0000-4000-8000-00000000000b', 'tenant-b-seller@example.invalid');
-- Company access (crm_has_empresa_access) requires an active profile.
insert into public.profiles(id, name, active) values
  ('13000000-0000-4000-8000-00000000000a', 'Vendedor A', true),
  ('13000000-0000-4000-8000-00000000000b', 'Vendedor B', true)
on conflict (id) do update set active = true;
-- "Sellers view own CRM leads" requires the seller app role.
insert into public.user_roles(user_id, role) values
  ('13000000-0000-4000-8000-00000000000a', 'seller'::public.app_role),
  ('13000000-0000-4000-8000-00000000000b', 'seller'::public.app_role);
insert into public.crm_empresas(id, name, slug) values
  ('23000000-0000-4000-8000-00000000000a', 'Tenant A fixture', 'tenant-a-fixture'),
  ('23000000-0000-4000-8000-00000000000b', 'Tenant B fixture', 'tenant-b-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('23000000-0000-4000-8000-00000000000a', '13000000-0000-4000-8000-00000000000a', 'seller', true),
  ('23000000-0000-4000-8000-00000000000b', '13000000-0000-4000-8000-00000000000b', 'seller', true);

insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('73000000-0000-4000-8000-00000000000a', 'Funil A', '13000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-00000000000a'),
  ('73000000-0000-4000-8000-00000000000b', 'Funil B', '13000000-0000-4000-8000-00000000000b', '23000000-0000-4000-8000-00000000000b');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id) values
  ('74000000-0000-4000-8000-00000000000a', '73000000-0000-4000-8000-00000000000a', 'Novo', '23000000-0000-4000-8000-00000000000a'),
  ('74000000-0000-4000-8000-00000000000b', '73000000-0000-4000-8000-00000000000b', 'Novo', '23000000-0000-4000-8000-00000000000b');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('73000000-0000-4000-8000-00000000000a', '13000000-0000-4000-8000-00000000000a', 0, '23000000-0000-4000-8000-00000000000a'),
  ('73000000-0000-4000-8000-00000000000b', '13000000-0000-4000-8000-00000000000b', 0, '23000000-0000-4000-8000-00000000000b');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('53000000-0000-4000-8000-00000000000a', '13000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-00000000000a', 'Agente A', 'prospecting', 'active'),
  ('53000000-0000-4000-8000-00000000000b', '13000000-0000-4000-8000-00000000000b', '23000000-0000-4000-8000-00000000000b', 'Agente B', 'prospecting', 'active');
-- The same phone in both companies: each company keeps its own conversation and lead.
insert into public.conversations(id, agent_id, empresa_id, contact_number, status) values
  ('63000000-0000-4000-8000-00000000000a', '53000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-00000000000a', '5541999990000', 'active'),
  ('63000000-0000-4000-8000-00000000000b', '53000000-0000-4000-8000-00000000000b', '23000000-0000-4000-8000-00000000000b', '5541999990000', 'active');
insert into public.messages(id, conversation_id, role, content, created_at) values
  ('93000000-0000-4000-8000-00000000000a', '63000000-0000-4000-8000-00000000000a', 'user', 'Oi A', now()),
  ('93000000-0000-4000-8000-00000000000b', '63000000-0000-4000-8000-00000000000b', 'user', 'Oi B', now());
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, conversation_id, contact_name, contact_number, assigned_seller_id) values
  ('83000000-0000-4000-8000-00000000000a', '23000000-0000-4000-8000-00000000000a', '73000000-0000-4000-8000-00000000000a', '74000000-0000-4000-8000-00000000000a', '63000000-0000-4000-8000-00000000000a', 'Cliente A', '5541999990000', '13000000-0000-4000-8000-00000000000a'),
  ('83000000-0000-4000-8000-00000000000b', '23000000-0000-4000-8000-00000000000b', '73000000-0000-4000-8000-00000000000b', '74000000-0000-4000-8000-00000000000b', '63000000-0000-4000-8000-00000000000b', 'Cliente B', '5541999990000', '13000000-0000-4000-8000-00000000000b');

-- Act as the seller of A through the API role.
select set_config('request.jwt.claims', '{"sub":"13000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);
set local role authenticated;

select extensions.is(
  (select count(*)::integer from public.crm_leads where empresa_id = '23000000-0000-4000-8000-00000000000b'),
  0, 'seller of A reads no lead of B'
);
select extensions.is(
  (select count(*)::integer from public.crm_leads where contact_number = '5541999990000'),
  1, 'the same phone returns only the lead of A'
);
select extensions.is(
  (select count(*)::integer from public.conversations where empresa_id = '23000000-0000-4000-8000-00000000000b'),
  0, 'seller of A reads no conversation of B'
);
select extensions.is(
  (select count(*)::integer from public.messages where conversation_id = '63000000-0000-4000-8000-00000000000b'),
  0, 'seller of A reads no message of B'
);
select extensions.is(
  (select count(*)::integer from public.pipelines where empresa_id = '23000000-0000-4000-8000-00000000000b'),
  0, 'seller of A reads no pipeline of B'
);
select extensions.is(
  (select count(*)::integer from public.pipeline_stages where empresa_id = '23000000-0000-4000-8000-00000000000b'),
  0, 'seller of A reads no stage of B'
);

-- Writes on B rows silently match nothing (RLS), or are refused.
create temp table tenant_write_attempts(label text, affected integer);
grant all on tenant_write_attempts to authenticated;
do $$
declare v integer;
begin
  begin
    update public.crm_leads set contact_name = 'invadido'
      where id = '83000000-0000-4000-8000-00000000000b';
    get diagnostics v = row_count;
  exception when insufficient_privilege then v := 0;
  end;
  insert into tenant_write_attempts values ('lead_update', v);
  begin
    update public.conversations set contact_name = 'invadido'
      where id = '63000000-0000-4000-8000-00000000000b';
    get diagnostics v = row_count;
  exception when insufficient_privilege then v := 0;
  end;
  insert into tenant_write_attempts values ('conversation_update', v);
  begin
    delete from public.messages where id = '93000000-0000-4000-8000-00000000000b';
    get diagnostics v = row_count;
  exception when insufficient_privilege then v := 0;
  end;
  insert into tenant_write_attempts values ('message_delete', v);
end;
$$;
select extensions.is(
  (select affected from tenant_write_attempts where label = 'lead_update'), 0,
  'seller of A cannot rename a lead of B'
);
select extensions.is(
  (select affected from tenant_write_attempts where label = 'conversation_update'), 0,
  'seller of A cannot change a conversation of B'
);
select extensions.is(
  (select affected from tenant_write_attempts where label = 'message_delete'), 0,
  'seller of A cannot delete a message of B'
);
select extensions.throws_ok(
  $$insert into public.crm_leads(empresa_id, pipeline_id, stage_id, contact_name, contact_number)
    values ('23000000-0000-4000-8000-00000000000b', '73000000-0000-4000-8000-00000000000b',
      '74000000-0000-4000-8000-00000000000b', 'Plantado', '5541988887777')$$,
  '42501', null,
  'seller of A cannot create a lead inside B'
);

reset role;
select extensions.is(
  (select contact_name from public.crm_leads where id = '83000000-0000-4000-8000-00000000000b'),
  'Cliente B', 'the lead of B is unchanged'
);
select extensions.is(
  (select count(*)::integer from public.messages where id = '93000000-0000-4000-8000-00000000000b'),
  1, 'the message of B is still there'
);

select * from extensions.finish();
rollback;
