-- Base de Leads (28/10): só entra na campanha quem tem WhatsApp confirmado, e o funil do painel.
-- Dado sintético, volta no rollback; nenhum provedor, mensagem ou efeito externo é tocado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8285500-0000-4000-8000-000000000001', 'bl-owner@example.invalid'),
  ('e8285500-0000-4000-8000-000000000003', 'bl-member@example.invalid');
insert into public.profiles(id, active) values
  ('e8285500-0000-4000-8000-000000000001', true),
  ('e8285500-0000-4000-8000-000000000003', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('e8285500-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8285500-0000-4000-8000-000000000001', 'Synthetic Base de Leads owner')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug) values
  ('e8285500-0000-4000-8000-000000000010', 'Base de Leads fixture', 'base-leads-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8285500-0000-4000-8000-000000000010', 'e8285500-0000-4000-8000-000000000001', 'admin', true),
  ('e8285500-0000-4000-8000-000000000010', 'e8285500-0000-4000-8000-000000000003', 'admin', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8285500-0000-4000-8000-000000000030', 'e8285500-0000-4000-8000-000000000001',
   'e8285500-0000-4000-8000-000000000010', 'Base prospecting', 'prospecting', 'active');
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds) values
  ('e8285500-0000-4000-8000-000000000101', 'e8285500-0000-4000-8000-000000000001',
   'e8285500-0000-4000-8000-000000000010', 'e8285500-0000-4000-8000-000000000030', 'Base rascunho', 'pending', 'whatsapp', 90);

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;

-- O núcleo ficou fechado; a porta pública continua a mesma.
select ok(not has_function_privilege('authenticated',
  'private.eva_campaign_import_leads_batch_core(uuid,text,jsonb,jsonb)', 'EXECUTE'), 'the core import is closed to the API roles');
select ok(has_function_privilege('authenticated',
  'public.eva_campaign_import_leads_batch(uuid,text,jsonb,jsonb)', 'EXECUTE'), 'signed-in users still reach the import');
select ok(not has_function_privilege('anon',
  'public.eva_campaign_import_leads_batch(uuid,text,jsonb,jsonb)', 'EXECUTE'), 'anon cannot import');
select ok(has_function_privilege('authenticated', 'public.eva_base_leads_funnel(uuid)', 'EXECUTE'), 'signed-in users reach the funnel');
select ok(not has_function_privilege('anon', 'public.eva_base_leads_funnel(uuid)', 'EXECUTE'), 'anon cannot read the funnel');
select ok(has_function_privilege('authenticated', 'public.eva_base_leads_funnel_region(uuid,text,text)', 'EXECUTE'), 'signed-in users reach the region funnel');
select ok(not has_function_privilege('anon', 'public.eva_base_leads_funnel_region(uuid,text,text)', 'EXECUTE'), 'anon cannot read the region funnel');

-- Quem não é Diretoria não importa nem lê o funil.
select pg_temp.act_as('e8285500-0000-4000-8000-000000000003');
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8285500-0000-4000-8000-000000000101', 'lote-membro-1', '{}', '[]')$q$,
  'campaign_audience_director_required');
select pg_temp.expect_error($q$select * from public.eva_base_leads_funnel('e8285500-0000-4000-8000-000000000010')$q$,
  'base_leads_director_required');
select pg_temp.expect_error($q$select * from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'ddd')$q$,
  'base_leads_director_required');

select pg_temp.act_as('e8285500-0000-4000-8000-000000000001');
-- Lote: 2 confirmados entram; 3 sem confirmação (falta, falso, texto) nunca chegam ao núcleo.
select is((public.eva_campaign_import_leads_batch('e8285500-0000-4000-8000-000000000101', 'lote-base-0001',
  '{"uf":"PR","product":"mobimedical"}', jsonb_build_array(
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '11111111000111', 'name', 'Padaria P1',
      'phone', '41988500001', 'city', 'CURITIBA', 'uf', 'PR', 'cnae', '5611203', 'faixa', 'P1', 'fonte', 'ifood',
      'segment', 'restaurantes', 'praca', 'curitiba'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '22222222000122', 'name', 'Mei P2',
      'phone', '41988500002', 'city', 'LONDRINA', 'uf', 'PR', 'cnae', '9602501', 'faixa', 'P2', 'fonte', 'receita'),
    jsonb_build_object('cnpj', '33333333000133', 'phone', '41988500003'),
    jsonb_build_object('whatsapp_confirmado', false, 'cnpj', '44444444000144', 'phone', '41988500004'),
    jsonb_build_object('whatsapp_confirmado', 'sim', 'cnpj', '55555555000155', 'phone', '41988500005'))))->>'inserted',
  '2', 'only the two confirmed contacts enter');
select is((select count(*)::integer from public.blast_contacts where campaign_id = 'e8285500-0000-4000-8000-000000000101'), 2,
  'the campaign holds only the confirmed contacts');
select ok(not exists (select 1 from public.blast_contacts where campaign_id = 'e8285500-0000-4000-8000-000000000101'
  and phone in ('5541988500003', '5541988500004', '5541988500005')), 'no unconfirmed number got in');
select is((select (public.eva_campaign_import_leads_batch('e8285500-0000-4000-8000-000000000101', 'lote-base-0002', '{}',
  jsonb_build_array(jsonb_build_object('cnpj', '66666666000166', 'phone', '41988500006'))))->'excluded'->>'sem_whatsapp_confirmado'),
  '1', 'the exclusion names the reason');
select is((public.eva_campaign_import_leads_batch('e8285500-0000-4000-8000-000000000101', 'lote-base-0002', '{}',
  jsonb_build_array(jsonb_build_object('cnpj', '66666666000166', 'phone', '41988500006'))))->>'received',
  '1', 'a replay keeps counting the dropped row in received');
select is((select custom_vars->>'faixa' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001'), 'P1',
  'the contact keeps its band');
select is((select custom_vars->>'fonte_base' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500002'), 'receita',
  'the contact keeps its source');
select is((select custom_vars->>'whatsapp' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001'), 'confirmado',
  'the contact records the WhatsApp confirmation');
select is((select custom_vars->>'canal' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001'), 'DISPARO_RECEITA_MEI',
  'the core still sets the channel');

-- Funil: só conta quem foi disparado; faixa e fonte vêm do contato.
update public.blast_contacts set status = 'sent'
 where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001';
update public.blast_contacts set status = 'replied'
 where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500002';
select is((select dispatched from public.eva_base_leads_funnel('e8285500-0000-4000-8000-000000000010')
  where origin = 'ifood' and band = 'P1'), 1, 'the funnel counts the P1 iFood dispatch');
select is((select replied from public.eva_base_leads_funnel('e8285500-0000-4000-8000-000000000010')
  where origin = 'receita' and band = 'P2'), 1, 'the funnel counts the P2 reply');
select is((select bought from public.eva_base_leads_funnel('e8285500-0000-4000-8000-000000000010')
  where origin = 'ifood' and band = 'P1'), 0, 'nobody bought yet');
select is((select count(*)::integer from public.eva_base_leads_funnel('e8285500-0000-4000-8000-000000000010')), 2,
  'two source and band groups');
select pg_temp.expect_error($q$select * from public.eva_base_leads_funnel(null)$q$, 'base_leads_director_required');

-- Produto x DDD e cidade: a mesma conta por região, só para o produto pedido.
select is((select custom_vars->>'produto' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001'), 'mobimedical',
  'the contact keeps the product of the campaign');
select is((select dispatched from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'ddd')
  where region = '41'), 2, 'two dispatches in DDD 41');
select is((select replied from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'ddd')
  where region = '41'), 1, 'the reply counts in its DDD');
select is((select count(*)::integer from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'cidade')), 2,
  'two cities');
select is((select count(*)::integer from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'freemobi', 'ddd')), 0,
  'another product has no dispatch');
select pg_temp.expect_error($q$select * from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'x; drop', 'ddd')$q$,
  'base_leads_invalid_request');
select is((select custom_vars->>'praca' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001'), 'curitiba',
  'the contact keeps the pilot city for separate results');
select is((select custom_vars->>'segmento' from public.blast_contacts
  where campaign_id = 'e8285500-0000-4000-8000-000000000101' and phone = '5541988500001'), 'restaurantes',
  'the contact keeps its segment');
select is((select dispatched from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'praca')
  where region = 'curitiba'), 1, 'results by pilot city');
select is((select dispatched from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'segmento')
  where region = 'restaurantes'), 1, 'results by segment');
select pg_temp.expect_error($q$select * from public.eva_base_leads_funnel_region('e8285500-0000-4000-8000-000000000010', 'mobimedical', 'bairro')$q$,
  'base_leads_invalid_request');

select * from extensions.finish();
rollback;
