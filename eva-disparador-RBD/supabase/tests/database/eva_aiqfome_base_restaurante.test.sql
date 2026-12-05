-- Ponte Aiqfome -> campanha, segmento Restaurante (09/11). Dado sintético, volta no rollback;
-- nenhum provedor, mensagem ou efeito externo é tocado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(19);

insert into auth.users(id, email) values
  ('e8290100-0000-4000-8000-000000000001', 'aiq-owner@example.invalid'),
  ('e8290100-0000-4000-8000-000000000004', 'aiq-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8290100-0000-4000-8000-000000000001', true),
  ('e8290100-0000-4000-8000-000000000004', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('e8290100-0000-4000-8000-000000000001', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8290100-0000-4000-8000-000000000001', 'Synthetic Aiqfome owner')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug) values
  ('e8290100-0000-4000-8000-000000000010', 'Aiq fixture', 'aiq-fixture'),
  ('e8290100-0000-4000-8000-000000000011', 'Aiq outra empresa', 'aiq-outra');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-000000000001', 'admin', true),
  ('e8290100-0000-4000-8000-000000000011', 'e8290100-0000-4000-8000-000000000001', 'admin', true);
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8290100-0000-4000-8000-000000000030', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000010', 'Aiq prospecting', 'prospecting', 'active'),
  ('e8290100-0000-4000-8000-000000000031', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000011', 'Aiq prospecting 2', 'prospecting', 'active');
-- 101 rascunho do teste; 102 outra campanha; 103 rodando sem segmento; 104 rodando com segmento running;
-- 105 rodando com segmento idle; 111 outra empresa.
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds) values
  ('e8290100-0000-4000-8000-000000000101', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-000000000030', 'Aiq rascunho', 'pending', 'whatsapp', 90),
  ('e8290100-0000-4000-8000-000000000102', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-000000000030', 'Aiq outra', 'pending', 'whatsapp', 90),
  ('e8290100-0000-4000-8000-000000000111', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000011', 'e8290100-0000-4000-8000-000000000031', 'Aiq outra empresa', 'pending', 'whatsapp', 90);
-- Campanhas em andamento: o gatilho que bloqueia o início com o disparo desligado fica fora só para o dado do teste.
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds) values
  ('e8290100-0000-4000-8000-000000000103', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-000000000030', 'Aiq rodando sem segmento', 'running', 'whatsapp', 90),
  ('e8290100-0000-4000-8000-000000000104', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-000000000030', 'Aiq rodando segmento running', 'running', 'whatsapp', 90),
  ('e8290100-0000-4000-8000-000000000105', 'e8290100-0000-4000-8000-000000000001',
   'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-000000000030', 'Aiq rodando segmento idle', 'running', 'whatsapp', 90);
set local session_replication_role = origin;
insert into public.blast_campaign_segments(campaign_id, empresa_id, segmento, status) values
  ('e8290100-0000-4000-8000-000000000104', 'e8290100-0000-4000-8000-000000000010', 'restaurante', 'running'),
  ('e8290100-0000-4000-8000-000000000105', 'e8290100-0000-4000-8000-000000000010', 'restaurante', 'idle');
-- Já recebeu em outra campanha (0201); na própria campanha com telefone formatado (0203); outra empresa, mesmo telefone (0117).
insert into public.blast_contacts(campaign_id, phone, status, source_system) values
  ('e8290100-0000-4000-8000-000000000102', '5544988000201', 'sent', 'upload'),
  ('e8290100-0000-4000-8000-000000000101', '+55 (44) 98800-0203', 'pending', 'upload'),
  ('e8290100-0000-4000-8000-000000000111', '5544988000117', 'sent', 'upload');
-- CNPJ 22222222000122 já é contato da campanha (loja 11).
insert into public.blast_contacts(campaign_id, phone, status, source_system, source_cnpj_digits, cnpj_digits) values
  ('e8290100-0000-4000-8000-000000000101', '5544988000999', 'pending', 'upload', '22222222000122', '22222222000122');
-- Opt-out por supressão (0301), blacklist da dona (0302) e bloqueio global (0303).
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('e8290100-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test',
  private.eva_whatsapp_destination_hash('5544988000301'));
insert into public.blacklist(user_id, phone) values ('e8290100-0000-4000-8000-000000000001', '5544988000302');
insert into private.crm_global_contact_blocks(channel, contact_key, reason_code)
values ('whatsapp', encode(extensions.digest('5544988000303', 'sha256'), 'hex'), 'opt_out');
-- Clientes: lead A (PAGANTE) por telefone 0112, lead B (CANCELADO) por telefone 0113, lead C (PAGANTE) só por CNPJ.
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('e8290100-0000-4000-8000-0000000000a1', 'Funil Aiq', 'e8290100-0000-4000-8000-000000000001', 0, 'e8290100-0000-4000-8000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('e8290100-0000-4000-8000-0000000000a2', 'e8290100-0000-4000-8000-0000000000a1', 'Novo', 0, '#64748b', 'e8290100-0000-4000-8000-000000000010');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name) values
  ('e8290100-0000-4000-8000-0000000000b1', 'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-0000000000a1', 'e8290100-0000-4000-8000-0000000000a2', 'Cliente A'),
  ('e8290100-0000-4000-8000-0000000000b2', 'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-0000000000a1', 'e8290100-0000-4000-8000-0000000000a2', 'Cliente B'),
  ('e8290100-0000-4000-8000-0000000000b3', 'e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-0000000000a1', 'e8290100-0000-4000-8000-0000000000a2', 'Cliente C');
insert into public.crm_lead_identities(empresa_id, lead_id, kind, canonical_value, display_value) values
  ('e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-0000000000b1', 'phone', '5544988000112', '5544988000112'),
  ('e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-0000000000b2', 'phone', '5544988000113', '5544988000113')
on conflict do nothing;
insert into private.eva_customer_documents(empresa_id, lead_id, kind, document, source) values
  ('e8290100-0000-4000-8000-000000000010', 'e8290100-0000-4000-8000-0000000000b3', 'cnpj', '33333333000133', 'aiq-test');
-- Estado do cliente sintético (a função real depende de contratos financeiros).
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable as $f$
  select jsonb_build_object('status', case p_client_id
    when 'e8290100-0000-4000-8000-0000000000b1' then 'PAGANTE'
    when 'e8290100-0000-4000-8000-0000000000b2' then 'CANCELADO'
    when 'e8290100-0000-4000-8000-0000000000b3' then 'PAGANTE'
    else 'OPORTUNIDADE' end)
$f$;

-- Catálogo sintético: 1 cidade e 17 lojas.
-- 1 ok; 2 ok (fixo antes); 3 só fixo (nem é candidata); 4 mesmo número da 1; 5 descadastrado; 6 já recebeu em outra campanha;
-- 7 já na campanha (telefone formatado); 8 ok; 9 ok (CNPJ X); 10 CNPJ X repetido; 11 CNPJ já na campanha; 12 cliente;
-- 13 cancelado; 14 cliente só pelo CNPJ; 15 blacklist; 16 bloqueio global; 17 mesmo telefone de outra empresa (entra).
insert into private.aiqfome_catalog_cities(id, source_key, display_name, source_url, first_observed_at, last_observed_at) values
  ('e8290100-0000-4000-8000-0000000000c1', 'maringa-pr', 'Maringá',
   'https://aiqfome.com/restaurantes/maringa-PR', now(), now());
insert into private.aiqfome_catalog_stores(id, city_id, source_store_id, display_name, source_url, first_observed_at, last_observed_at)
select ('e8290100-0000-4000-8000-0000000001' || lpad(n::text, 2, '0'))::uuid,
       'e8290100-0000-4000-8000-0000000000c1', (1000 + n)::text, 'Loja ' || n,
       'https://aiqfome.com/PR/maringa/loja-' || n, now(), now()
  from generate_series(1, 17) n;
insert into private.aiqfome_catalog_store_contacts(store_id, phones, observed_at)
select ('e8290100-0000-4000-8000-0000000001' || lpad(v.n::text, 2, '0'))::uuid,
       jsonb_build_array(jsonb_build_object('raw', v.ph, 'e164', '55' || v.ph, 'kind', 'MOBILE')), now()
  from (values (1,'44988000101'),(4,'44988000101'),(5,'44988000301'),(6,'44988000201'),(7,'44988000203'),
               (8,'44988000108'),(9,'44988000109'),(10,'44988000110'),(11,'44988000111'),(12,'44988000112'),
               (13,'44988000113'),(14,'44988000114'),(15,'44988000302'),(16,'44988000303'),(17,'44988000117')) v(n, ph);
insert into private.aiqfome_catalog_store_contacts(store_id, phones, observed_at) values
  ('e8290100-0000-4000-8000-000000000102', '[{"raw":"4433334444","e164":"554433334444","kind":"LANDLINE"},{"raw":"44988000102","e164":"5544988000102","kind":"MOBILE"}]', now()),
  ('e8290100-0000-4000-8000-000000000103', '[{"raw":"4433335555","e164":"554433335555","kind":"LANDLINE"}]', now());
-- CNPJs das lojas (referência confirmada da base).
insert into private.aiqfome_base_references(base_key, record_ref, base_revision, city_source_key, source_store_id, source_url, provenance)
select 'aiq-teste', 'ref-' || v.n, 'r1', 'maringa-pr', (1000 + v.n)::text, 'https://aiqfome.com/PR/maringa/loja-' || v.n,
       jsonb_build_object('cnpj', v.c)
  from (values (9,'11111111000111'),(10,'11111111000111'),(11,'22222222000122'),(14,'33333333000133')) v(n, c);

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

select ok(not has_function_privilege('anon', 'public.eva_aiqfome_base_restaurante_import(uuid,text,jsonb)', 'EXECUTE'), 'anon cannot import');
select ok(has_function_privilege('authenticated', 'public.eva_aiqfome_base_restaurante_import(uuid,text,jsonb)', 'EXECUTE'), 'signed-in users reach the import');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.aiqfome_base_restaurante'), false, 'the flag ships off');

select pg_temp.act_as('e8290100-0000-4000-8000-000000000001');
select pg_temp.expect_error($q$select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000101', 'lote-aiq-0001', '{"uf":"PR"}')$q$,
  'aiqfome_base_restaurante_flag_off');

-- Liga a flag só nesta transação de teste.
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.aiqfome_base_restaurante';

select pg_temp.act_as('e8290100-0000-4000-8000-000000000004');
select pg_temp.expect_error($q$select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000101', 'lote-aiq-0001', '{"uf":"PR"}')$q$,
  'campaign_audience_director_required');
select pg_temp.act_as('e8290100-0000-4000-8000-000000000001');
select pg_temp.expect_error($q$select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000101', 'lote-aiq-0001', '{}')$q$,
  'campaign_audience_invalid_request');
select pg_temp.expect_error($q$select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000999', 'lote-aiq-0001', '{"uf":"PR"}')$q$,
  'campaign_audience_not_found');
-- Campanha em andamento: sem segmento restaurante, ou com ele em execução, recusa (o contato sairia no disparo).
select pg_temp.expect_error($q$select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000103', 'lote-aiq-0103', '{"uf":"PR"}')$q$,
  'campaign_audience_not_draft');
select pg_temp.expect_error($q$select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000104', 'lote-aiq-0104', '{"uf":"PR"}')$q$,
  'campaign_audience_not_draft');
-- Segmento restaurante ainda idle numa campanha por segmentos: aceita (cidade inexistente, nada entra).
select is((select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000105', 'lote-aiq-0105', '{"cidade":"zzz"}') ->> 'replayed')::boolean,
  false, 'a running campaign with an idle restaurante segment accepts the batch');

-- Lote: entram 1, 2, 8, 9 e 17; o resto sai por motivo.
select is((select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000101', 'lote-aiq-0001',
  '{"uf":"PR","cidade":"Maringá"}') ->> 'inserted')::integer, 5, 'five stores enter');
select is((select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000101', 'lote-aiq-0001',
  '{"uf":"PR","cidade":"Maringá"}') ->> 'replayed')::boolean, true, 'same batch key replays');
select is((select excluded from private.eva_campaign_audience_imports
            where campaign_id = 'e8290100-0000-4000-8000-000000000101' and batch_key = 'lote-aiq-0001'),
  '{"opt_out":3,"cliente":2,"cancelado":1,"ja_na_campanha":2,"repetido_no_lote":2,"ja_recebeu_ou_em_outra_campanha":1}'::jsonb,
  'phone/CNPJ duplicates, opt-outs, blacklist, global block, clients and cancelled are counted by reason');
select is((select count(*)::integer from public.blast_contacts
            where campaign_id = 'e8290100-0000-4000-8000-000000000101' and source_system = 'aiqfome' and segmento = 'restaurante'),
  5, 'aiqfome contacts carry the restaurante segment');
select is((select count(*)::integer from public.blast_contacts
            where campaign_id = 'e8290100-0000-4000-8000-000000000101' and source_system = 'aiqfome'
              and custom_vars ->> 'origem' = 'aiqfome' and custom_vars ->> 'fonte_base' = 'aiqfome'
              and custom_vars ->> 'uf' = 'PR' and custom_vars ->> 'cidade' = 'Maringá' and not (custom_vars ? 'ofertado')),
  5, 'origin is recorded for LGPD and nothing is marked offered');
select is((select status::text from public.blast_campaign_segments
            where campaign_id = 'e8290100-0000-4000-8000-000000000101' and segmento = 'restaurante'),
  'idle', 'the restaurante segment is created idle');
select ok(exists (select 1 from public.blast_contacts where campaign_id = 'e8290100-0000-4000-8000-000000000101'
            and source_system = 'aiqfome' and phone = '5544988000117'),
  'the same phone in another company does not exclude the store');
select is((select count(*)::integer from private.eva_campaign_audience_imports
            where campaign_id = 'e8290100-0000-4000-8000-000000000101' and source = 'aiqfome_catalog'),
  1, 'the batch is logged with the aiqfome source');
-- Segundo lote não repete ninguém.
select is((select public.eva_aiqfome_base_restaurante_import('e8290100-0000-4000-8000-000000000101', 'lote-aiq-0002',
  '{"uf":"PR"}') ->> 'inserted')::integer, 0, 'a second batch inserts nobody twice');

select * from finish();
rollback;
