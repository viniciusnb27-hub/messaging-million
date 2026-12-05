-- Importação da Base de Leads grava blast_contacts.metadata (17/11/2026). Dado sintético, volta no
-- rollback; nenhum provedor, mensagem ou efeito externo é tocado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8280400-0000-4000-8000-000000000001', 'meta-owner@example.invalid');
insert into public.profiles(id, active) values ('e8280400-0000-4000-8000-000000000001', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e8280400-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8280400-0000-4000-8000-000000000001', 'Synthetic metadata owner')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug) values
  ('e8280400-0000-4000-8000-000000000010', 'Meta fixture', 'meta-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8280400-0000-4000-8000-000000000010', 'e8280400-0000-4000-8000-000000000001', 'admin', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8280400-0000-4000-8000-000000000030', 'e8280400-0000-4000-8000-000000000001',
   'e8280400-0000-4000-8000-000000000010', 'Meta prospecting', 'prospecting', 'active');
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds) values
  ('e8280400-0000-4000-8000-000000000101', 'e8280400-0000-4000-8000-000000000001',
   'e8280400-0000-4000-8000-000000000010', 'e8280400-0000-4000-8000-000000000030', 'Meta rascunho', 'pending', 'whatsapp', 90);

select set_config('request.jwt.claims', json_build_object('sub', 'e8280400-0000-4000-8000-000000000001', 'role', 'authenticated')::text, true);
select set_config('request.jwt.claim.sub', 'e8280400-0000-4000-8000-000000000001', true);
select set_config('request.jwt.claim.role', 'authenticated', true);

select is((select (public.eva_campaign_import_leads_batch('e8280400-0000-4000-8000-000000000101', 'lote-meta-0001',
  '{"product":"mobimedical"}', jsonb_build_array(
    -- MEI com prefixo de CNPJ e CPF no fim.
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '64164298000101', 'name', 'LANCHES DO RICHARD', 'razao_social', '64.164.298 RICHARD DA SILVA 12345678901',
      'phone', '41988000501', 'city', 'Curitiba', 'uf', 'PR', 'cnae', '5611201', 'tipo_pessoa', 'mei',
      'tem_ifood', true, 'porte', 'mei', 'nome_fantasia', 'Lanches do Richard'),
    -- Não-MEI com primeiro nome do sócio vindo do Cofre.
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '11222333000144', 'name', 'Padaria Boa Massa',
      'phone', '41988000502', 'city', 'Curitiba', 'uf', 'PR', 'cnae', '1091102', 'tipo_pessoa', 'empresa',
      'tem_ifood', false, 'porte', 'epp', 'nome_fantasia', 'Boa Massa', 'primeiro_nome', 'MARCIA'),
    -- Primeiro nome com dígito: não é confiável, vira nulo.
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '55666777000188', 'name', 'Mercado Central',
      'phone', '41988000503', 'city', 'Curitiba', 'uf', 'PR', 'cnae', '4711301', 'tipo_pessoa', 'empresa',
      'porte', 'demais', 'primeiro_nome', 'Jo4o'))))->>'inserted')::integer, 3, 'three contacts enter');

select is((select metadata->>'razao_social' from public.blast_contacts where phone = '5541988000501'),
  'RICHARD DA SILVA 12345678901', 'razao_social comes from the Receita field, without the CNPJ prefix, not from the fantasy name');
select is((select (metadata->>'mei')::boolean from public.blast_contacts where phone = '5541988000501'), true, 'MEI is flagged');
select ok((select not (metadata ? 'primeiro_nome') from public.blast_contacts where phone = '5541988000501'),
  'the MEI first name is left to the processor');
select is((select metadata->>'cnae' from public.blast_contacts where phone = '5541988000501'), '5611201', 'cnae is kept');
select is((select metadata->>'cidade' from public.blast_contacts where phone = '5541988000501'), 'Curitiba',
  'cidade follows custom_vars');
select is((select metadata->>'nome_fantasia' from public.blast_contacts where phone = '5541988000501'), 'Lanches do Richard', 'nome_fantasia is stored');
select is((select (metadata->>'tem_ifood')::boolean from public.blast_contacts where phone = '5541988000501'), true, 'tem_ifood is stored');
select is((select metadata->>'porte' from public.blast_contacts where phone = '5541988000501'), 'mei', 'porte is stored');
select is((select custom_vars->>'canal' from public.blast_contacts where phone = '5541988000501'), 'DISPARO_RECEITA_MEI', 'custom_vars stay');

select is((select (metadata->>'mei')::boolean from public.blast_contacts where phone = '5541988000502'), false, 'non-MEI is flagged false');
select is((select metadata->>'primeiro_nome' from public.blast_contacts where phone = '5541988000502'), 'Marcia', 'partner first name is kept');
select ok((select not (metadata ? 'primeiro_nome') from public.blast_contacts where phone = '5541988000503'),
  'a first name with a digit is dropped (null)');
select ok(not exists (select 1 from public.blast_contacts where campaign_id = 'e8280400-0000-4000-8000-000000000101'
  and metadata->>'primeiro_nome' ~ '\d'), 'no first name carries a digit');

-- Reimportação: tem_ifood não volta de true para false.
select public.eva_campaign_import_leads_batch('e8280400-0000-4000-8000-000000000101', 'lote-meta-0002', '{}',
  jsonb_build_array(jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '64164298000101', 'phone', '41988000501',
    'tipo_pessoa', 'mei', 'tem_ifood', false)));
select is((select (metadata->>'tem_ifood')::boolean from public.blast_contacts where phone = '5541988000501'), true,
  'tem_ifood never goes back to false');

select * from extensions.finish();
rollback;
