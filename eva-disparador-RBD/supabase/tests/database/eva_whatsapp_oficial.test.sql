-- WhatsApp oficial (Cloud API da Meta), 20261026350000: provedor meta_cloud, número oficial
-- fora do roteador, janela de 24 horas, custo estimado, templates e permissões.
-- Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('f1000000-0000-4000-8000-000000000001', 'oficial-owner@example.invalid')
on conflict (id) do nothing;
set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('f1100000-0000-4000-8000-000000000001', 'Oficial empresa', 'oficial-empresa-fixture', true);
set local session_replication_role = origin;

-- ── Flag e provedor ──────────────────────────────────────────────────────────────────────
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.whatsapp_cloud'),
  false, 'flag eva.whatsapp_cloud começa desligada');

-- O gatilho de identidade roda (sem replica) e aceita meta_cloud.
insert into public.devices(id, user_id, name, instance_name, provider) values
  ('f1300000-0000-4000-8000-000000000001', 'f1000000-0000-4000-8000-000000000001', 'Oficial',
   '109876543210', 'META_CLOUD ');
select is(
  (select provider from public.devices where id = 'f1300000-0000-4000-8000-000000000001'),
  'meta_cloud', 'devices aceita e normaliza o provedor meta_cloud');
select throws_ok(
  $$insert into public.devices(user_id, name, instance_name, provider)
    values ('f1000000-0000-4000-8000-000000000001', 'x', 'oficial-x', 'twilio')$$,
  '22023', 'invalid_device_provider', 'outro provedor continua recusado');

insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('f1300000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001', 'MOBIMEDICAL');
insert into private.eva_whatsapp_official_numbers(device_id, empresa_id, phone_number_id, waba_id, purposes)
values ('f1300000-0000-4000-8000-000000000001', 'f1100000-0000-4000-8000-000000000001',
        '109876543210', '200000000001', array['atendimento', 'cobranca']);

select lives_ok(
  $$update private.eva_whatsapp_official_numbers set purposes = array['disparo']
     where device_id = 'f1300000-0000-4000-8000-000000000001'$$,
  'número oficial aceita finalidade disparo após a extensão de 05/12');
select throws_ok(
  $$update private.eva_whatsapp_official_numbers set purposes = array['desconhecido']
     where device_id = 'f1300000-0000-4000-8000-000000000001'$$,
  '23514', null, 'finalidade desconhecida continua recusada');

-- ── Roteador de chips ────────────────────────────────────────────────────────────────────
select ok(
  pg_get_functiondef('private.eva_chip_router_candidates(uuid,text,uuid,uuid,text)'::regprocedure)
    like '%d.provider <> ''meta_cloud'' or d.id is not distinct from p_preferred%',
  'roteador só devolve o número oficial quando ele é o chip preferido');

-- ── Webhook (service_role) ───────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  public.eva_whatsapp_official_resolve('109876543210') ->> 'enabled', 'false',
  'resolve acha o número e informa a flag desligada');
select is(public.eva_whatsapp_official_resolve('999'), null, 'Phone Number ID desconhecido: nada');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f1100000-0000-4000-8000-000000000001', 'eva.whatsapp_cloud', true);
select is(
  public.eva_whatsapp_official_resolve('109876543210') ->> 'enabled', 'true',
  'com a flag ligada na empresa, o webhook processa');

select is(
  public.eva_whatsapp_official_window('f1300000-0000-4000-8000-000000000001', '5511999990001') ->> 'open',
  'false', 'sem mensagem do cliente, a janela está fechada (só template)');
select public.eva_whatsapp_official_record_inbound(
  'f1300000-0000-4000-8000-000000000001', '5511999990001', now() - interval '2 hours');
select is(
  public.eva_whatsapp_official_window('f1300000-0000-4000-8000-000000000001', '5511999990001') ->> 'open',
  'true', 'mensagem do cliente há 2 horas abre a janela');
select public.eva_whatsapp_official_record_inbound(
  'f1300000-0000-4000-8000-000000000001', '5511999990002', now() - interval '25 hours');
select is(
  public.eva_whatsapp_official_window('f1300000-0000-4000-8000-000000000001', '5511999990002') ->> 'templateRequired',
  'true', 'mensagem há 25 horas: só template aprovado');

select is(
  public.eva_whatsapp_official_record_cost(
    'f1300000-0000-4000-8000-000000000001', 'wamid.utility-1', 'utility', true, 'PMP', null) ->> 'recorded',
  'true', 'mensagem de utilidade cobrada é gravada');
select is(
  (select estimated_cost from private.eva_whatsapp_official_message_costs
    where provider_message_id = 'wamid.utility-1'),
  0.006800::numeric(12, 6), 'custo estimado de utilidade vem da tabela de preços');
select is(
  public.eva_whatsapp_official_record_cost(
    'f1300000-0000-4000-8000-000000000001', 'wamid.utility-1', 'utility', true, 'PMP', null) ->> 'recorded',
  'false', 'o mesmo status repetido não cobra duas vezes');
select public.eva_whatsapp_official_record_cost(
  'f1300000-0000-4000-8000-000000000001', 'wamid.service-1', 'service', false, 'PMP', null);
select is(
  (select estimated_cost from private.eva_whatsapp_official_message_costs
    where provider_message_id = 'wamid.service-1'),
  0::numeric(12, 6), 'atendimento dentro da janela não tem custo');
select is(
  public.eva_whatsapp_official_record_cost(
    'f1300000-0000-4000-8000-000000000099', 'wamid.x', 'marketing', true, 'PMP', null) ->> 'reason',
  'not_official_number', 'dispositivo que não é oficial não grava custo');

select is(
  public.eva_whatsapp_official_templates_upsert(
    'f1100000-0000-4000-8000-000000000001', '200000000001',
    '[{"name":"cobranca_vencida","language":"pt_BR","category":"UTILITY","status":"PENDING","variablesCount":2},
      {"name":"codigo_acesso","language":"pt_BR","category":"AUTHENTICATION","status":"APPROVED"}]'::jsonb),
  2, 'sincronização grava os templates');
select is(
  public.eva_whatsapp_official_template_status(
    '200000000001', 'cobranca_vencida', 'pt_BR', 'REJECTED', 'Conteúdo promocional', '123'),
  1, 'status do webhook atualiza o template');
select is(
  (select status || ':' || rejected_reason from private.eva_whatsapp_official_templates
    where name = 'cobranca_vencida'),
  'REJECTED:Conteúdo promocional', 'recusa guarda o motivo');
select public.eva_whatsapp_official_templates_upsert(
  'f1100000-0000-4000-8000-000000000001', '200000000001',
  '[{"name":"codigo_acesso","language":"pt_BR","category":"AUTHENTICATION","status":"APPROVED"}]'::jsonb);
select is(
  (select status from private.eva_whatsapp_official_templates where name = 'cobranca_vencida'),
  'DELETED', 'template que sumiu da Meta fica como excluído');
select throws_ok(
  $$select public.eva_whatsapp_official_templates_upsert(
      'f1100000-0000-4000-8000-000000000001', '300000000009', '[]'::jsonb)$$,
  '22023', 'official_waba_not_registered', 'WABA de outra empresa é recusado');

-- ── Tela: sem usuário, recusa ────────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select throws_ok(
  $$select public.eva_whatsapp_official_overview('f1100000-0000-4000-8000-000000000001')$$,
  '42501', null, 'overview exige usuário com acesso à empresa');

-- ── Permissões ───────────────────────────────────────────────────────────────────────────
select ok(not has_function_privilege('authenticated', 'public.eva_whatsapp_official_resolve(text)', 'execute'),
  'resolve é só service_role');
select ok(not has_function_privilege('authenticated',
  'public.eva_whatsapp_official_record_cost(uuid,text,text,boolean,text,text)', 'execute'),
  'gravar custo é só service_role');
select ok(not has_function_privilege('authenticated',
  'public.eva_whatsapp_official_templates_upsert(uuid,text,jsonb)', 'execute'),
  'gravar templates é só service_role');
select ok(not has_function_privilege('anon', 'public.eva_whatsapp_official_overview(uuid)', 'execute'),
  'anon não lê o overview');
select ok(has_function_privilege('authenticated', 'public.eva_whatsapp_official_overview(uuid)', 'execute'),
  'authenticated chama o overview (a função confere a empresa)');
select ok(not has_table_privilege('authenticated', 'private.eva_whatsapp_official_numbers', 'select'),
  'tabela private fora do alcance do navegador');
select ok(
  (select bool_and(c.relrowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'private' and c.relkind = 'r' and c.relname like 'eva_whatsapp_official_%'),
  'RLS ligada nas tabelas do número oficial');

select * from extensions.finish();
rollback;
