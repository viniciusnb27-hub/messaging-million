-- Eva Vende V1.1, frente A: prova de origem da venda (20261113000000_eva_vender_prova_origem.sql).
-- Cobre: criar por produto é DEFINER e grava a prova privada (balcão e Campo); quem não é vendedor
-- não cria; o navegador (authenticated) não grava field_sale direto nem troca para field_sale; o
-- lead gravado direto pelo navegador não vira "criado pelo vendedor"; lead antigo (lead_created
-- anterior ao corte) continua reconhecido; a prova não é legível pelo navegador. Tudo sintético e
-- revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(20);

-- 01 Diretoria · 02 franqueado (sem papel seller) · 03 vendedor
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('a1a00000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'a1a0-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 3) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('a1a00000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Franqueado','Vendedor'])[n], 'a1a0-user-' || n || '@example.test', true
from generate_series(1, 3) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('a1a00000-0000-0000-0000-000000000010', 'A1A Prova', 'a1a-prova', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'a1a00000-0000-0000-0000-000000000010', ('a1a00000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 3) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('a1a00000-0000-0000-0000-000000000001', 'c_level'),
  ('a1a00000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('a1a00000-0000-0000-0000-000000000003', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'a1a00000-0000-0000-0000-000000000001', true, 'a1a00000-0000-0000-0000-000000000001', 'a1a0 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

-- Funil MobiMedical (busca antiga: EM_CONTATO + DEGUSTACAO_REALIZADA).
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('a1a00000-0000-0000-0000-000000000301', 'A1A funil', 'a1a00000-0000-0000-0000-000000000001', 0,
  'a1a00000-0000-0000-0000-000000000010');
select set_config('eva.funil_sync', 'on', true);
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id, funnel_key, funnel_block, funnel_mode) values
  ('a1a00000-0000-0000-0000-000000000303', 'a1a00000-0000-0000-0000-000000000301', 'Em contato', 0, 'slate',
   'a1a00000-0000-0000-0000-000000000010', 'EM_CONTATO', 'VENDA', 'LIVRE'),
  ('a1a00000-0000-0000-0000-000000000304', 'a1a00000-0000-0000-0000-000000000301', 'Degustação realizada', 1, 'slate',
   'a1a00000-0000-0000-0000-000000000010', 'DEGUSTACAO_REALIZADA', 'VENDA', 'LIVRE');
select set_config('eva.funil_sync', '', true);
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
values ('a1a00000-0000-0000-0000-000000000301', 'a1a00000-0000-0000-0000-000000000003', 1,
  'a1a00000-0000-0000-0000-000000000010'),
  -- O franqueado alcança o funil (a checar acha o funil); só o papel seller falta.
  ('a1a00000-0000-0000-0000-000000000301', 'a1a00000-0000-0000-0000-000000000002', 2,
  'a1a00000-0000-0000-0000-000000000010');

-- Franquia com o vendedor (mesmo arranjo do teste E1).
select set_config('request.jwt.claims', '{"sub":"a1a00000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select set_config('a1a0.bu', (public.eva_revenda_create('a1a00000-0000-0000-0000-000000000010', 'Franquia A', 'A1A-A',
  'a1a00000-0000-0000-0000-000000000002', 'a1a0 franquia A', 'a1a0-create-a-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('a1a00000-0000-0000-0000-000000000010', current_setting('a1a0.bu')::uuid,
  'a1a00000-0000-0000-0000-000000000003', true, 'CLT', 'vendedor entra', 'a1a0-team-a-03');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('a1a00000-0000-0000-0000-000000000010', 'eva.vendedor_nova_venda', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

-- 1. Catálogo: DEFINER com search_path, anon fora, prova e corte privados com RLS.
select ok((select prosecdef and proconfig::text like '%search_path%' from pg_proc
    where oid = 'public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text)'::regprocedure)
    and not has_function_privilege('anon', 'public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text)', 'execute')
    and has_function_privilege('authenticated', 'public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text)', 'execute'),
  'criar por produto: DEFINER, search_path fixo, EXECUTE só para authenticated');
select ok((select bool_and(c.relrowsecurity) from pg_class c
    where c.oid in ('private.eva_seller_sale_provenance'::regclass, 'private.eva_seller_sale_provenance_cutoff'::regclass))
    and not has_table_privilege('authenticated', 'private.eva_seller_sale_provenance', 'select')
    and not has_table_privilege('authenticated', 'private.eva_seller_sale_provenance', 'insert')
    and not has_table_privilege('anon', 'private.eva_seller_sale_provenance', 'insert'),
  'prova privada: RLS ligada e sem leitura/escrita para authenticated e anon');

-- V1.3: origem pap exige o modo Campo ligado e o vendedor com perfil de campo.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('a1a00000-0000-0000-0000-000000000010', 'eva.vender_campo', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
insert into private.eva_sales_seller_profiles (empresa_id, seller_user_id, employment_type, active, work_mode)
values ('a1a00000-0000-0000-0000-000000000010', 'a1a00000-0000-0000-0000-000000000003', 'CLT', true, 'field')
on conflict (empresa_id, seller_user_id) do update set active = true, work_mode = 'field';

-- 2. A RPC cria a venda com prova.
select set_config('request.jwt.claims', '{"sub":"a1a00000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select set_config('a1a0.balcao', public.eva_vendedor_venda_criar('a1a00000-0000-0000-0000-000000000010', 'Cliente Balcão',
  '(41) 97777-2001', null, null, 'MOBIMEDICAL')::text, true);
select set_config('a1a0.pap', public.eva_vendedor_venda_criar('a1a00000-0000-0000-0000-000000000010', 'Cliente Rua',
  '(41) 97777-2002', null, null, 'MOBIMEDICAL', 'pap')::text, true);
-- Telas antigas (NovaVendaDialog): chamada de 5 argumentos.
select set_config('a1a0.antiga', public.eva_vendedor_venda_criar('a1a00000-0000-0000-0000-000000000010', 'Cliente Tela Antiga',
  '(41) 97777-2007', null, 'obs')::text, true);
reset role;
select is(current_setting('a1a0.balcao')::jsonb->>'status', 'criado', 'RPC: venda de balcão criada');
select is((select array_agg(k order by k) from jsonb_object_keys(current_setting('a1a0.antiga')::jsonb) k)::text
    || ':' || (current_setting('a1a0.antiga')::jsonb->>'status'),
  '{leadId,status,whatsappValidado}:criado', 'RPC de 5 argumentos: cria com o retorno de sempre (sem productCode)');
select ok(exists (select 1 from private.eva_seller_sale_provenance p
      where p.lead_id = (current_setting('a1a0.antiga')::jsonb->>'leadId')::uuid
        and p.origin = 'seller_portal' and p.seller_id = 'a1a00000-0000-0000-0000-000000000003')
    and private.eva_vender_lead_created_by_seller((current_setting('a1a0.antiga')::jsonb->>'leadId')::uuid,
      'a1a00000-0000-0000-0000-000000000003'),
  'RPC de 5 argumentos: grava a prova seller_portal e o lead é reconhecido como do vendedor');
select is((select origin || ':' || seller_id::text from private.eva_seller_sale_provenance
    where lead_id = (current_setting('a1a0.balcao')::jsonb->>'leadId')::uuid),
  'seller_portal:a1a00000-0000-0000-0000-000000000003', 'RPC: prova seller_portal do próprio vendedor');
select is((select l.routing_source || ':' || p.origin from public.crm_leads l
    join private.eva_seller_sale_provenance p on p.lead_id = l.id
    where l.id = (current_setting('a1a0.pap')::jsonb->>'leadId')::uuid),
  'field_sale:field_sale', 'RPC com origem pap: lead field_sale com prova field_sale (o gatilho deixa a RPC gravar)');
select ok(private.eva_vender_lead_created_by_seller((current_setting('a1a0.balcao')::jsonb->>'leadId')::uuid,
    'a1a00000-0000-0000-0000-000000000003'),
  'lead da RPC é reconhecido como criado pelo vendedor');
select is(private.eva_sale_origin('a1a00000-0000-0000-0000-000000000010', (current_setting('a1a0.balcao')::jsonb->>'leadId')::uuid)
    || '/' || private.eva_sale_origin('a1a00000-0000-0000-0000-000000000010', (current_setting('a1a0.pap')::jsonb->>'leadId')::uuid),
  'seller_portal/field_sale', 'origem padronizada: seller_portal (balcão) e field_sale (Campo)');

-- 3. Sem papel de vendedor não cria (a checagem da policy foi para o corpo).
select set_config('request.jwt.claims', '{"sub":"a1a00000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('a1a00000-0000-0000-0000-000000000010', 'Cliente Franqueado',
    '(41) 97777-2003', null, null, 'MOBIMEDICAL')$$,
  '42501', null, 'quem não é vendedor não cria venda pela RPC');
reset role;
select is((select count(*)::integer from public.crm_leads where contact_number = '5541977772003'), 0,
  'recusa não deixa lead gravado');

-- 4. Navegador direto: field_sale recusado; lead sem prova não vira "criado pelo vendedor".
select set_config('request.jwt.claims', '{"sub":"a1a00000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
      assigned_seller_id, routing_source)
    values ('a1a00000-0000-0000-0000-000000000901', 'a1a00000-0000-0000-0000-000000000010',
      'a1a00000-0000-0000-0000-000000000301', 'a1a00000-0000-0000-0000-000000000303', 'Direto Rua',
      '5541977772004', 'a1a00000-0000-0000-0000-000000000003', 'field_sale')$$,
  '42501', 'A origem de venda de campo só é gravada pelo portal do vendedor.',
  'authenticated: insert direto com field_sale é recusado');
select lives_ok($$insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
      assigned_seller_id)
    values ('a1a00000-0000-0000-0000-000000000902', 'a1a00000-0000-0000-0000-000000000010',
      'a1a00000-0000-0000-0000-000000000301', 'a1a00000-0000-0000-0000-000000000303', 'Direto Balcão',
      '5541977772005', 'a1a00000-0000-0000-0000-000000000003')$$,
  'authenticated: insert direto sem field_sale segue a RLS de hoje');
select throws_ok($$update public.crm_leads set routing_source = 'field_sale'
    where id = 'a1a00000-0000-0000-0000-000000000902'$$,
  '42501', 'A origem de venda de campo só é gravada pelo portal do vendedor.',
  'authenticated: trocar para field_sale no update é recusado');
select lives_ok($$update public.crm_leads set notes = 'editado'
    where id = (current_setting('a1a0.pap')::jsonb->>'leadId')::uuid$$,
  'authenticated: editar lead que já é field_sale (sem trocar a origem) continua livre');
select throws_ok($$insert into private.eva_seller_sale_provenance(lead_id, empresa_id, seller_id, origin)
    values ('a1a00000-0000-0000-0000-000000000902', 'a1a00000-0000-0000-0000-000000000010',
      'a1a00000-0000-0000-0000-000000000003', 'seller_portal')$$,
  '42501', null, 'authenticated: não grava a prova direto');
reset role;
select ok(exists (select 1 from public.crm_lead_audit_events a
      where a.lead_id = 'a1a00000-0000-0000-0000-000000000902' and a.action = 'lead_created'
        and a.actor_user_id = 'a1a00000-0000-0000-0000-000000000003')
    and not private.eva_vender_lead_created_by_seller('a1a00000-0000-0000-0000-000000000902',
      'a1a00000-0000-0000-0000-000000000003'),
  'lead gravado direto (com lead_created do vendedor, depois do corte) não é reconhecido sem a prova');
select isnt(private.eva_sale_origin('a1a00000-0000-0000-0000-000000000010', 'a1a00000-0000-0000-0000-000000000902'),
  'seller_portal', 'lead gravado direto não ganha a origem seller_portal');

-- 5. Lead antigo (lead_created anterior ao corte) continua reconhecido.
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number,
  assigned_seller_id, created_at)
values ('a1a00000-0000-0000-0000-000000000903', 'a1a00000-0000-0000-0000-000000000010',
  'a1a00000-0000-0000-0000-000000000301', 'a1a00000-0000-0000-0000-000000000303', 'Cliente Antigo',
  '5541977772006', 'a1a00000-0000-0000-0000-000000000003', timestamptz '2026-11-01 12:00:00-03');
insert into public.crm_lead_audit_events(empresa_id, lead_id, actor_user_id, source, action, metadata, created_at)
values ('a1a00000-0000-0000-0000-000000000010', 'a1a00000-0000-0000-0000-000000000903',
  'a1a00000-0000-0000-0000-000000000003', 'crm', 'lead_created',
  '{"assigned_seller_id":"a1a00000-0000-0000-0000-000000000003"}',
  (select cutoff_at - interval '1 day' from private.eva_seller_sale_provenance_cutoff));
set local session_replication_role = origin;
select ok(private.eva_vender_lead_created_by_seller('a1a00000-0000-0000-0000-000000000903',
    'a1a00000-0000-0000-0000-000000000003'),
  'lead antigo (lead_created antes do corte, sem prova) continua reconhecido');
select is(private.eva_sale_origin('a1a00000-0000-0000-0000-000000000010', 'a1a00000-0000-0000-0000-000000000903'),
  'seller_portal', 'lead antigo mantém a origem seller_portal');

select * from finish();
rollback;
