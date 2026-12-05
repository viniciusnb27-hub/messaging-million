-- Escala S4 (28/10): público de MEI da Base de Leads para campanhas. Dado sintético, volta
-- no rollback; nenhum provedor, mensagem ou efeito externo é tocado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8280300-0000-4000-8000-000000000001', 's4-owner@example.invalid'),
  ('e8280300-0000-4000-8000-000000000003', 's4-member@example.invalid'),
  ('e8280300-0000-4000-8000-000000000004', 's4-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8280300-0000-4000-8000-000000000001', true),
  ('e8280300-0000-4000-8000-000000000003', true),
  ('e8280300-0000-4000-8000-000000000004', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('e8280300-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8280300-0000-4000-8000-000000000001', 'Synthetic S4 owner')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug) values
  ('e8280300-0000-4000-8000-000000000010', 'S4 fixture', 's4-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8280300-0000-4000-8000-000000000010', 'e8280300-0000-4000-8000-000000000001', 'admin', true),
  ('e8280300-0000-4000-8000-000000000010', 'e8280300-0000-4000-8000-000000000003', 'admin', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('e8280300-0000-4000-8000-000000000010', 'e8280300-0000-4000-8000-000000000003', 'campaigns:manage', 'grant', 'Synthetic S4 member');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8280300-0000-4000-8000-000000000030', 'e8280300-0000-4000-8000-000000000001',
   'e8280300-0000-4000-8000-000000000010', 'S4 prospecting', 'prospecting', 'active');
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds) values
  ('e8280300-0000-4000-8000-000000000101', 'e8280300-0000-4000-8000-000000000001',
   'e8280300-0000-4000-8000-000000000010', 'e8280300-0000-4000-8000-000000000030', 'S4 rascunho', 'pending', 'whatsapp', 90),
  ('e8280300-0000-4000-8000-000000000102', 'e8280300-0000-4000-8000-000000000001',
   'e8280300-0000-4000-8000-000000000010', 'e8280300-0000-4000-8000-000000000030', 'S4 outra', 'pending', 'whatsapp', 90),
  ('e8280300-0000-4000-8000-000000000103', 'e8280300-0000-4000-8000-000000000001',
   'e8280300-0000-4000-8000-000000000010', 'e8280300-0000-4000-8000-000000000030', 'S4 pausada', 'paused', 'whatsapp', 90);
-- Já recebeu em outra campanha (…0201), pendente em outra campanha ativa (…0202), na própria campanha (…0203).
insert into public.blast_contacts(campaign_id, phone, status, source_system) values
  ('e8280300-0000-4000-8000-000000000102', '5541988000201', 'sent', 'upload'),
  ('e8280300-0000-4000-8000-000000000102', '5541988000202', 'pending', 'upload'),
  ('e8280300-0000-4000-8000-000000000101', '5541988000203', 'pending', 'upload');
-- Opt-out por supressão (…0301), blacklist da dona (…0302), bloqueio global do Cofre (…0303).
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('e8280300-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test',
  private.eva_whatsapp_destination_hash('5541988000301'));
insert into public.blacklist(user_id, phone) values ('e8280300-0000-4000-8000-000000000001', '5541988000302');
insert into private.crm_global_contact_blocks(channel, contact_key, reason_code)
values ('whatsapp', encode(extensions.digest('5541988000303', 'sha256'), 'hex'), 'opt_out');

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

select ok(not has_function_privilege('anon', 'public.eva_campaign_import_leads_batch(uuid,text,jsonb,jsonb)', 'EXECUTE'), 'anon cannot import');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_import_leads_batch(uuid,text,jsonb,jsonb)', 'EXECUTE'), 'signed-in users reach the import');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_audience_import_guard(uuid)', 'EXECUTE'), 'signed-in users reach the guard');
select ok(not has_function_privilege('authenticated', 'private.eva_import_mobile(text)', 'EXECUTE'), 'the phone helper stays private');
select ok(not has_table_privilege('authenticated', 'private.eva_campaign_audience_imports', 'SELECT'), 'the import log is closed to the API roles');

select is(private.eva_import_mobile('(41) 98800-0001'), '5541988000001', '11 digits become a canonical mobile');
select is(private.eva_import_mobile('+55 41 98800-0001'), '5541988000001', '13 digits stay');
select ok(private.eva_import_mobile('4133334444') is null, 'a landline is refused');
select ok(private.eva_import_mobile('41988888888') is null, 'a repeated subscriber number is refused');
select ok(private.eva_import_mobile(null) is null, 'null is refused');

-- Quem não é Diretoria não importa nem consulta a porta de entrada.
select pg_temp.act_as('e8280300-0000-4000-8000-000000000004');
select pg_temp.expect_error($q$select public.eva_campaign_audience_import_guard('e8280300-0000-4000-8000-000000000101')$q$,
  'campaign_audience_director_required');
select pg_temp.act_as('e8280300-0000-4000-8000-000000000003');
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'lote-membro-1', '{}', '[]')$q$,
  'campaign_audience_director_required');

select pg_temp.act_as('e8280300-0000-4000-8000-000000000001');
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000103', 'lote-pausada-1', '{}', '[]')$q$,
  'campaign_audience_not_draft');
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000999', 'lote-nada-1', '{}', '[]')$q$,
  'campaign_audience_not_found');
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'curto', '{}', '[]')$q$,
  'campaign_audience_invalid_request');
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'lote-grande-1', '{}',
  (select jsonb_agg(jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '12345678000195', 'phone', '41988000000')) from generate_series(1, 201)))$q$,
  'campaign_audience_batch_too_large');
select is((public.eva_campaign_audience_import_guard('e8280300-0000-4000-8000-000000000101')->>'total')::integer, 1,
  'the guard counts the contact already there');

-- O lote: 1 entra, 1 entra com 13 dígitos, e o resto sai por motivo.
select is((select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'lote-mei-0001',
  '{"uf":"PR","city":"Curitiba"}', jsonb_build_array(
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '11.111.111/0001-11', 'name', 'Ana MEI', 'phone', '(41) 98800-0101', 'city', 'Curitiba', 'uf', 'PR', 'cnae', '5611-2/01'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '22222222000122', 'name', 'Beto MEI', 'phone', '+5541988000102'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '33333333000133', 'phone', '4133334444'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '123', 'phone', '41988000104'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '44444444000144', 'phone', '41988000101'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '55555555000155', 'phone', '41988000203'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '66666666000166', 'phone', '41988000201'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '77777777000177', 'phone', '41988000202'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '88888888000188', 'phone', '41988000301'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '99999999000199', 'phone', '41988000302'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '10101010000110', 'phone', '41988000303'),
    jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '12121212000112', 'phone', '41988000105'))))->>'inserted', '3',
  'three valid MEIs enter');
select is((select count(*)::integer from public.blast_contacts where campaign_id = 'e8280300-0000-4000-8000-000000000101'
  and source_system = 'cofre_receita_mei'), 3, 'three contacts carry the Receita MEI origin');
select ok(not exists (select 1 from public.blast_contacts where campaign_id = 'e8280300-0000-4000-8000-000000000101'
  and source_system = 'cofre_receita_mei' and phone in ('5541988000201', '5541988000202', '5541988000203',
  '5541988000301', '5541988000302', '5541988000303', '5541983333444')), 'no excluded number got in');
select is((select excluded from private.eva_campaign_audience_imports where batch_key = 'lote-mei-0001'),
  '{"opt_out": 3, "cnpj_invalido": 1, "ja_na_campanha": 1, "repetido_no_lote": 1, "celular_invalido": 1, "ja_recebeu_ou_em_outra_campanha": 2}'::jsonb,
  'every exclusion has its own reason');
select is((select source_type from public.blast_campaigns where id = 'e8280300-0000-4000-8000-000000000101'),
  'eva_leads_receita', 'the campaign records the origin for the ROAS');
select is((select total_contacts from public.blast_campaigns where id = 'e8280300-0000-4000-8000-000000000101'), 4,
  'the campaign total follows');
select is((select custom_vars->>'canal' from public.blast_contacts where campaign_id = 'e8280300-0000-4000-8000-000000000101'
  and phone = '5541988000101'), 'DISPARO_RECEITA_MEI', 'the contact keeps the channel');
select is((select status::text from public.blast_contacts where campaign_id = 'e8280300-0000-4000-8000-000000000101'
  and phone = '5541988000101'), 'pending', 'the contact waits for the launch');

-- Idempotente: o mesmo lote não insere de novo.
select is((select (public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'lote-mei-0001', '{}', '[]'))->>'replayed')::boolean,
  true, 'the same batch key replays');
select is((select count(*)::integer from public.blast_contacts where campaign_id = 'e8280300-0000-4000-8000-000000000101'), 4,
  'replay inserts nothing');
-- Outro lote com os mesmos números não duplica.
select is((select (public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'lote-mei-0002', '{}',
  jsonb_build_array(jsonb_build_object('whatsapp_confirmado', true, 'cnpj', '11111111000111', 'phone', '41988000101'))))->'excluded'->>'ja_na_campanha'),
  '1', 'a second batch does not duplicate');
select is((select count(*)::integer from public.eva_event_ledger where event_type = 'CAMPAIGN_AUDIENCE_IMPORTED'
  and aggregate_id = 'e8280300-0000-4000-8000-000000000101'), 2, 'one ledger row per new batch');
select ok(not exists (select 1 from public.eva_event_ledger where event_type = 'CAMPAIGN_AUDIENCE_IMPORTED'
  and payload::text like '%98800%'), 'the ledger holds no phone');

-- Depois de um envio, a lista não muda mais.
update public.blast_contacts set status = 'sent' where campaign_id = 'e8280300-0000-4000-8000-000000000101' and phone = '5541988000101';
select pg_temp.expect_error($q$select public.eva_campaign_import_leads_batch('e8280300-0000-4000-8000-000000000101', 'lote-mei-0003', '{}', '[]')$q$,
  'campaign_audience_already_sent');

select * from extensions.finish();
rollback;
