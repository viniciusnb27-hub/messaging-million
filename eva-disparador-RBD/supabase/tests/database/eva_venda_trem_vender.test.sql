-- Synthetic database contract only: no patient, provider, or production data.
-- Trem "vender" (20261109130000): aceite do chat com fidelidade, alerta de chip sem agente,
-- telefone completo no casamento de venda e painel de funil por campanha. Tudo atrás de flags
-- novas, nascidas DESLIGADAS. Nenhuma chamada externa; toda linha é fixture e volta no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Flags e superfície ───────────────────────────────────────────────────────────────────────
select extensions.is(
  (select count(*)::integer from private.eva_feature_flag_defaults
    where flag_key in ('eva.chat_aceite_fidelidade', 'eva.alerta_chip_sem_agente',
                       'eva.telefone_completo_venda', 'eva.funil_campanha') and enabled = false),
  4, 'as quatro flags nascem desligadas');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_whatsapp_chat_aceite_fidelidade(uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_whatsapp_chat_aceite_fidelidade(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_whatsapp_chat_aceite_fidelidade(uuid)', 'EXECUTE'),
  'a flag do aceite só é lida pelo serviço');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_chip_sem_agente_registrar(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_chip_sem_agente_registrar(uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_chip_sem_agente_registrar(uuid,uuid)', 'EXECUTE'),
  'só o serviço registra chip sem agente');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_venda_phone_match(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_venda_phone_key(text)', 'EXECUTE'),
  'o casamento de telefone não é superfície de API');
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_funil_campanha_report(uuid,date,date)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_funil_campanha_report(uuid,date,date)', 'EXECUTE'),
  'o painel de funil é lido por quem está logado, nunca por anon');
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_chip_sem_agente'::regclass),
  'a tabela de chip sem agente tem RLS');

-- ── Fixtures ─────────────────────────────────────────────────────────────────────────────────
set local session_replication_role = replica;
insert into auth.users(id, aud, role, email, created_at, updated_at) values
  ('f9130000-0000-4000-8000-0000000000a1', 'authenticated', 'authenticated', 'venda.owner@example.invalid', now(), now()),
  ('f9130000-0000-4000-8000-0000000000a2', 'authenticated', 'authenticated', 'venda.fora@example.invalid', now(), now());
insert into public.profiles(id, active) values
  ('f9130000-0000-4000-8000-0000000000a1', true), ('f9130000-0000-4000-8000-0000000000a2', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('f9130000-0000-4000-8000-0000000000a1', 'c_level');
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'f9130000-0000-4000-8000-0000000000a1', 'Synthetic venda owner');
insert into public.crm_empresas(id, name, slug) values
  ('f9130000-0000-4000-8000-000000000001', 'Venda fixture', 'venda-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f9130000-0000-4000-8000-000000000001', 'f9130000-0000-4000-8000-0000000000a1', 'admin', true);
insert into public.agents(id, user_id, name, status) values
  ('f9130000-0000-4000-8000-0000000000b1', 'f9130000-0000-4000-8000-0000000000a1', 'Synthetic prospecting', 'active');
insert into public.devices(id, user_id, name, instance_name, status) values
  ('f9130000-0000-4000-8000-0000000000c1', 'f9130000-0000-4000-8000-0000000000a1', 'Chip sem agente', 'venda-chip-1', 'connected'),
  ('f9130000-0000-4000-8000-0000000000c2', 'f9130000-0000-4000-8000-0000000000a1', 'Chip outro', 'venda-chip-2', 'connected');
insert into public.conversations(id, agent_id, device_id, contact_number, contact_name, empresa_id, last_message_at, created_at) values
  ('f9130000-0000-4000-8000-0000000000d1', 'f9130000-0000-4000-8000-0000000000b1',
   'f9130000-0000-4000-8000-0000000000c1', '5541999930001', 'Lead sintetico',
   'f9130000-0000-4000-8000-000000000001', now(), now());

create function pg_temp.act_as_service() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  select set_config('request.jwt.claim.role', 'service_role', true);
$$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;

-- ── 1.3-B: flag do aceite com fidelidade ──────────────────────────────────────────────────────
select pg_temp.act_as_service();
set local role service_role;
select extensions.is(public.eva_whatsapp_chat_aceite_fidelidade('f9130000-0000-4000-8000-0000000000d1'), false,
  'flag desligada: aceite com o texto de sempre');
reset role;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9130000-0000-4000-8000-000000000001', 'eva.chat_aceite_fidelidade', true);
set local role service_role;
select extensions.is(public.eva_whatsapp_chat_aceite_fidelidade('f9130000-0000-4000-8000-0000000000d1'), true,
  'flag ligada na empresa: aceite cita fidelidade e multa');
select extensions.is(public.eva_whatsapp_chat_aceite_fidelidade('f9130000-0000-4000-8000-00000000ffff'), false,
  'conversa inexistente: texto de sempre');
reset role;
set local role anon;
select extensions.throws_ok(
  $$select public.eva_whatsapp_chat_aceite_fidelidade('f9130000-0000-4000-8000-0000000000d1')$$,
  '42501', null, 'anon não lê a flag do aceite');
reset role;

-- ── 1.3-E: chip sem agente receptivo ──────────────────────────────────────────────────────────
select pg_temp.act_as_service();
set local role service_role;
select extensions.is(
  public.eva_chip_sem_agente_registrar('f9130000-0000-4000-8000-0000000000c1', 'f9130000-0000-4000-8000-0000000000d1'),
  false, 'flag desligada: nada é registrado');
reset role;
select extensions.is((select count(*)::integer from private.eva_chip_sem_agente), 0, 'flag desligada: tabela vazia');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9130000-0000-4000-8000-000000000001', 'eva.alerta_chip_sem_agente', true);
set local role service_role;
select extensions.is(
  public.eva_chip_sem_agente_registrar('f9130000-0000-4000-8000-0000000000c2', 'f9130000-0000-4000-8000-0000000000d1'),
  false, 'chip que não é o da conversa não registra');
select extensions.is(
  public.eva_chip_sem_agente_registrar('f9130000-0000-4000-8000-0000000000c1', 'f9130000-0000-4000-8000-0000000000d1'),
  true, 'flag ligada: registra a mensagem sem agente');
select extensions.is(
  public.eva_chip_sem_agente_registrar('f9130000-0000-4000-8000-0000000000c1', 'f9130000-0000-4000-8000-0000000000d1'),
  true, 'segunda mensagem soma no mesmo chip');
reset role;
select extensions.is((select eventos from private.eva_chip_sem_agente
  where device_id = 'f9130000-0000-4000-8000-0000000000c1'), 2, 'uma linha por chip, com contagem');
select extensions.ok(
  private.eva_chip_alert_signals()::text like '%chip_sem_agente:f9130000-0000-4000-8000-0000000000c1%',
  'o alerta de chips da Diretoria ganha o sinal de chip sem agente');
select extensions.ok(
  private.eva_chip_alert_signals()::text not like '%f9130000-0000-4000-8000-0000000000c2%',
  'chip sem ocorrência não alerta');
update private.eva_chip_sem_agente set last_seen_at = now() - interval '3 hours'
 where device_id = 'f9130000-0000-4000-8000-0000000000c1';
select extensions.ok(
  private.eva_chip_alert_signals()::text not like '%chip_sem_agente:%',
  'fora da janela o sinal some (o ciclo avisa que voltou ao normal)');
update private.eva_chip_sem_agente set last_seen_at = now() where device_id = 'f9130000-0000-4000-8000-0000000000c1';
delete from private.eva_feature_flag_overrides
 where empresa_id = 'f9130000-0000-4000-8000-000000000001' and flag_key = 'eva.alerta_chip_sem_agente';
select extensions.ok(
  private.eva_chip_alert_signals()::text not like '%chip_sem_agente:%',
  'flag desligada depois: nenhum sinal, mesmo com linha antiga');

-- ── 1.3-F: telefone completo ──────────────────────────────────────────────────────────────────
select extensions.is(private.eva_venda_phone_key('(41) 99999-0001'), '5541999990001', 'chave: DDD + celular ganham 55');
select extensions.is(private.eva_venda_phone_key('+55 41 99999-0001'), '5541999990001', 'chave: com país fica igual');
select extensions.is(private.eva_venda_phone_key('554199990001'), '5541999990001', 'chave: celular sem o nono dígito ganha o 9');
select extensions.is(private.eva_venda_phone_key('99990001'), null::text, 'chave: sem DDD não tem chave');
select extensions.is(private.eva_venda_phone_match('f9130000-0000-4000-8000-000000000001', '5541999990001', '5511999990001'),
  true, 'flag desligada: os 8 últimos dígitos casam DDDs diferentes (comportamento de sempre)');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9130000-0000-4000-8000-000000000001', 'eva.telefone_completo_venda', true);
select extensions.is(private.eva_venda_phone_match('f9130000-0000-4000-8000-000000000001', '5541999990001', '5511999990001'),
  false, 'flag ligada: DDDs diferentes com o mesmo final não casam');
select extensions.is(private.eva_venda_phone_match('f9130000-0000-4000-8000-000000000001', '5541999990001', '(41) 99999-0001'),
  true, 'flag ligada: o mesmo número, escrito de outro jeito, casa');
select extensions.is(private.eva_venda_phone_match('f9130000-0000-4000-8000-000000000001', '554199990001', '5541999990001'),
  true, 'flag ligada: com e sem o nono dígito casam');
select extensions.is(private.eva_venda_phone_match('f9130000-0000-4000-8000-000000000001', '99990001', '5541999990001'),
  false, 'flag ligada: número sem DDD nunca casa');

-- O contexto da venda só vê a cobrança aberta do número completo.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9130000-0000-4000-8000-000000000001', 'eva.venda_autonoma_mei', true);
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id) values
  ('f9130000-0000-4000-8000-0000000000f1', 'f9130000-0000-4000-8000-000000000001', 'person', 'Cliente outro DDD',
   '5511999930001', 'test', 'venda-cu-1');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id) values
  ('f9130000-0000-4000-8000-000000000101', 'f9130000-0000-4000-8000-000000000001',
   'f9130000-0000-4000-8000-0000000000f1', 'venda-1', 'draft', 3990, 'test', 'venda-ct-1');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id) values
  ('f9130000-0000-4000-8000-000000000201', 'f9130000-0000-4000-8000-000000000001',
   'f9130000-0000-4000-8000-000000000101', 1, current_date, 3990, 'pending', 'test', 'venda-in-1');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, created_at) values
  ('f9130000-0000-4000-8000-000000000301', 'f9130000-0000-4000-8000-000000000001',
   'f9130000-0000-4000-8000-000000000201', 'asaas', 'venda-pay-1', 'pending', 3990, now() - interval '1 hour');
select pg_temp.act_as_service();
set local role service_role;
select extensions.is(
  (public.eva_venda_autonoma_context('f9130000-0000-4000-8000-0000000000d1')->>'pending_payment')::boolean, false,
  'flag ligada: cobrança de outro DDD com o mesmo final não vira "cobrança aberta" desta conversa');
reset role;
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f9130000-0000-4000-8000-000000000001' and flag_key = 'eva.telefone_completo_venda';
select pg_temp.act_as_service();
set local role service_role;
select extensions.is(
  (public.eva_venda_autonoma_context('f9130000-0000-4000-8000-0000000000d1')->>'pending_payment')::boolean, true,
  'flag desligada: o casamento por 8 dígitos de sempre');
reset role;

-- ── Painel de funil por campanha ──────────────────────────────────────────────────────────────
select pg_temp.act_as('f9130000-0000-4000-8000-0000000000a2');
set local role authenticated;
select extensions.throws_ok(
  $$select public.eva_funil_campanha_report('f9130000-0000-4000-8000-000000000001', current_date - 7, current_date)$$,
  '42501', null, 'quem não é gestor da empresa não lê o funil');
reset role;
select pg_temp.act_as('f9130000-0000-4000-8000-0000000000a1');
set local role authenticated;
select extensions.is(
  public.eva_funil_campanha_report('f9130000-0000-4000-8000-000000000001', current_date - 7, current_date)->>'enabled',
  'false', 'flag desligada: painel desligado, sem dado');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9130000-0000-4000-8000-000000000001', 'eva.funil_campanha', true);
insert into public.eva_meta_ads_objects(empresa_id, object_id, level, name, status, effective_status) values
  ('f9130000-0000-4000-8000-000000000001', '9001', 'campaign', 'Campanha com venda', 'ACTIVE', 'ACTIVE'),
  ('f9130000-0000-4000-8000-000000000001', '9002', 'campaign', 'Campanha sem venda', 'ACTIVE', 'ACTIVE');
insert into public.eva_meta_ads_insights_daily(empresa_id, level, object_id, insight_date, spend_cents, clicks, link_clicks) values
  ('f9130000-0000-4000-8000-000000000001', 'campaign', '9001', current_date, 6000, 80, 70),
  ('f9130000-0000-4000-8000-000000000001', 'campaign', '9001', current_date - 1, 4000, 60, 50),
  ('f9130000-0000-4000-8000-000000000001', 'campaign', '9002', current_date, 3000, 30, 20);
insert into private.eva_site_funnel_events(visit_id, event, path, device, utm_campaign) values
  ('f9130000-0000-4000-8000-0000000000e1', 'page_view', '/', 'mobile', '9001'),
  ('f9130000-0000-4000-8000-0000000000e2', 'page_view', '/', 'mobile', '9001'),
  ('f9130000-0000-4000-8000-0000000000e2', 'whatsapp_click', '/', 'mobile', '9001'),
  ('f9130000-0000-4000-8000-0000000000e3', 'page_view', '/', 'desktop', null);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('f9130000-0000-4000-8000-0000000000e9', 'f9130000-0000-4000-8000-000000000001', gen_random_uuid(), gen_random_uuid(),
   'Lead de anuncio', '5541999940001');
insert into public.crm_lead_origins(empresa_id, lead_id, source, external_id, attribution) values
  ('f9130000-0000-4000-8000-000000000001', 'f9130000-0000-4000-8000-0000000000e9', 'ANUNCIO_META', 'venda-origin-1',
   '{"channel":"ANUNCIO_META","utm_campaign":"9001"}');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id) values
  ('f9130000-0000-4000-8000-0000000000f2', 'f9130000-0000-4000-8000-000000000001', 'person', 'Cliente do anuncio',
   '5541999940001', 'test', 'venda-cu-2');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id) values
  ('f9130000-0000-4000-8000-000000000102', 'f9130000-0000-4000-8000-000000000001',
   'f9130000-0000-4000-8000-0000000000f2', 'f9130000-0000-4000-8000-0000000000e9', 'venda-2', 'active', 3990, 'test', 'venda-ct-2');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, external_charge_id, legacy_source, legacy_id) values
  ('f9130000-0000-4000-8000-000000000202', 'f9130000-0000-4000-8000-000000000001',
   'f9130000-0000-4000-8000-000000000102', 1, current_date, 3990, 'paid', 'pay_synthetic_1', 'test', 'venda-in-2');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at, created_at) values
  ('f9130000-0000-4000-8000-000000000302', 'f9130000-0000-4000-8000-000000000001',
   'f9130000-0000-4000-8000-000000000202', 'asaas', 'venda-pay-2', 'confirmed', 3990, now(), now());

select pg_temp.act_as('f9130000-0000-4000-8000-0000000000a1');
set local role authenticated;
select set_config('venda.funil', public.eva_funil_campanha_report('f9130000-0000-4000-8000-000000000001', current_date - 7, current_date)::text, true);
select extensions.is((current_setting('venda.funil')::jsonb->>'enabled'), 'true', 'flag ligada: painel ativo');
select extensions.is((current_setting('venda.funil')::jsonb->'rows'->0->>'id'), '9001', 'campanha de maior gasto primeiro');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'spend_cents')::integer), 10000, 'gasto da campanha soma os dias');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'link_clicks')::integer), 120, 'cliques no link');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'visits')::integer), 2, 'visitas por campanha (visitas distintas)');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'whatsapp_clicks')::integer), 1, 'cliques no WhatsApp');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'leads')::integer), 1, 'leads da campanha');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'pix_generated')::integer), 1, 'PIX gerado');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'paid')::integer), 1, 'pago');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->0->>'cac_cents')::integer), 10000, 'CAC = gasto ÷ pagos');
select extensions.is((current_setting('venda.funil')::jsonb->'rows'->1->>'id'), '9002', 'segunda campanha');
select extensions.is((current_setting('venda.funil')::jsonb->'rows'->1->>'cac_cents'), null::text, 'sem pagamento: CAC sem medição (nulo), nunca zero');
select extensions.is(((current_setting('venda.funil')::jsonb->'rows'->1->>'visits')::integer), 0, 'site medido e sem visita: zero');
select extensions.is(((current_setting('venda.funil')::jsonb->'totals'->>'visits')::integer), 3, 'total de visitas inclui as sem campanha');
select extensions.is(((current_setting('venda.funil')::jsonb->'totals'->>'cac_cents')::integer), 13000, 'CAC total = gasto total ÷ pagos');
select extensions.ok(
  not (current_setting('venda.funil') ~* '(cpf|e-mail|email|5541999940001|Lead de anuncio|Cliente do anuncio)'),
  'o painel não devolve dado pessoal');
-- Período sem nenhum evento do site: visitas e cliques ficam sem medição (nulo).
select extensions.is(
  (public.eva_funil_campanha_report('f9130000-0000-4000-8000-000000000001', current_date - 400, current_date - 390)->'totals'->>'visits'),
  null::text, 'sem evento do site no período: visitas sem medição');
select extensions.is(
  (public.eva_funil_campanha_report('f9130000-0000-4000-8000-000000000001', current_date - 400, current_date - 390)->'measured'->>'spend'),
  'false', 'sem insight no período: gasto sem medição');
reset role;

select * from extensions.finish();
rollback;
