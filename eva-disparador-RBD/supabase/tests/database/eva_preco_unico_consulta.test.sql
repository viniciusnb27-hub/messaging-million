-- 20261028270000_eva_preco_unico_consulta: preço único (cheio, assinante, dependente; cortesia,
-- degustação e inadimplente pagam cheio), 1ª consulta grátis na degustação e 2ª paga, agentes
-- e oferta financeira com cobrança única.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, PIX ou consulta real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('e1100000-0000-4000-8000-000000000001', 'Preço único fixture', 'preco-unico-fixture', true);
insert into auth.users(id, email) values ('e1000000-0000-4000-8000-000000000001', 'preco-unico@example.invalid');
insert into public.profiles(id, name, active) values ('e1000000-0000-4000-8000-000000000001', 'Dono sintético', true)
  on conflict(id) do update set active = true;
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e1100000-0000-4000-8000-000000000001', 'e1000000-0000-4000-8000-000000000001', 'admin', true);
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('e1900000-0000-4000-8000-000000000001', 'Funil', 'e1000000-0000-4000-8000-000000000001', 0,
   'e1100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('e1910000-0000-4000-8000-000000000001', 'e1900000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'e1100000-0000-4000-8000-000000000001');
-- Leads: 1 sem plano, 2 pagante, 3 dependente, 4 cortesia, 5 degustação (estado), 6 inadimplente,
-- 7 degustação real (consulta grátis).
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number)
select ('e1600000-0000-4000-8000-00000000000' || n)::uuid, 'e1100000-0000-4000-8000-000000000001',
       'e1900000-0000-4000-8000-000000000001', 'e1910000-0000-4000-8000-000000000001', 'Paciente ' || n,
       '554198887700' || n
  from generate_series(1, 7) n;
insert into public.eva_products(code, name, status, sales_enabled, billing_enabled)
values ('MOBIMEDICAL', 'MobiMedical', 'active', true, true)
on conflict(code) do update set status = 'active';
select set_config('test.product', (select id::text from public.eva_products where code = 'MOBIMEDICAL'), true);
insert into public.agents(id, user_id, empresa_id, name, type, status)
values ('e1300000-0000-4000-8000-000000000001', 'e1000000-0000-4000-8000-000000000001',
        'e1100000-0000-4000-8000-000000000001', 'Agente sintético', 'receptive', 'active');
insert into public.eva_clinic_product_config(empresa_id, product_id, provider_key, default_agent_id, base_url, enabled, effect_mode, metadata)
values ('e1100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid, 'MOBIMEDICAL',
        'e1300000-0000-4000-8000-000000000001', 'https://clinic.invalid', true, 'ACTIVE', '{}');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('e1100000-0000-4000-8000-000000000001', 'eva.clinic_paid_consultation', true);

-- ── 1. Preço por status (estado financeiro simulado, restaurado em seguida) ────────────────
create table pg_temp.fs_orig as
  select pg_get_functiondef('private.eva_patient_plan_financial_state(uuid,uuid,uuid)'::regprocedure) d;
create table pg_temp.fs_mock(client_id uuid primary key, st jsonb not null);
insert into pg_temp.fs_mock values
  ('e1600000-0000-4000-8000-000000000002', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"PREPAID"}'),
  ('e1600000-0000-4000-8000-000000000003', '{"financialStatus":"PAGANTE","role":"dependent"}'),
  ('e1600000-0000-4000-8000-000000000004', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"COURTESY","clinicCourtesyId":"e1a00000-0000-4000-8000-000000000001"}'),
  ('e1600000-0000-4000-8000-000000000005', '{"financialStatus":"PAGANTE","role":"holder","billingMode":"TRIAL","degustacaoId":"e1a00000-0000-4000-8000-000000000002"}'),
  ('e1600000-0000-4000-8000-000000000006', '{"financialStatus":"ATRASADO","role":"holder"}');
create or replace function private.eva_patient_plan_financial_state(p_empresa_id uuid, p_product_id uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select coalesce((select m.st from pg_temp.fs_mock m where m.client_id = p_client_id),
                  '{"financialStatus":"PENDENTE","role":"holder"}'::jsonb);
$$;

create function pg_temp.preco(p_client int, p_name text) returns bigint language sql as $$
  select (private.eva_clinic_paid_consultation_price('e1100000-0000-4000-8000-000000000001',
    current_setting('test.product')::uuid, ('e1600000-0000-4000-8000-00000000000' || p_client)::uuid, p_name)
    ->> 'amountCents')::bigint $$;

select extensions.is(pg_temp.preco(1, 'Cardiologia'), 14990::bigint, 'sem plano: especialista pelo preço cheio (149,90)');
select extensions.is(pg_temp.preco(1, 'Psicologia'), 7500::bigint, 'sem plano: psicologia pelo preço cheio (75,00)');
select extensions.is(pg_temp.preco(2, 'Cardiologia'), 9990::bigint, 'assinante PAGANTE: especialista 99,90');
select extensions.is(pg_temp.preco(2, 'Nutrição'), 4990::bigint, 'assinante PAGANTE: nutrição 49,90');
select extensions.is(pg_temp.preco(3, 'Cardiologia'), 9990::bigint, 'DEPENDENTE paga o preço de assinante');
select extensions.is(
  private.eva_clinic_paid_consultation_price('e1100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
    'e1600000-0000-4000-8000-000000000003', 'Cardiologia') ->> 'subscriberStatus',
  'DEPENDENTE', 'o dependente é reconhecido como dependente');
select extensions.is(pg_temp.preco(4, 'Cardiologia'), 14990::bigint, 'CORTESIA paga cheio');
select extensions.is(pg_temp.preco(5, 'Cardiologia'), 14990::bigint, 'DEGUSTACAO paga cheio (fora a 1ª consulta grátis)');
select extensions.is(pg_temp.preco(6, 'Psicologia'), 7500::bigint, 'INADIMPLENTE paga cheio');
select extensions.is(
  (private.eva_clinic_paid_consultation_price('e1100000-0000-4000-8000-000000000001',
    'e1600000-0000-4000-8000-000000000002', 'Cardiologia') ->> 'amountCents')::bigint,
  9990::bigint, 'a versão sem produto usa o produto da clínica da empresa');

do $$ begin execute (select d from pg_temp.fs_orig); end $$;
select extensions.ok(
  pg_get_functiondef('private.eva_patient_plan_financial_state(uuid,uuid,uuid)'::regprocedure) not like '%fs_mock%',
  'estado financeiro original restaurado');

-- ── 2. 1ª consulta grátis na degustação; a 2ª paga ─────────────────────────────────────────
insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
  payload, status, required_capability, risk_class, external_effect, reason_code, result)
values ('e1500000-0000-4000-8000-000000000001', 'e1100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
  'patient.clinic_degustacao.change', 'clinic.degustacao', 'e1a00000-0000-4000-8000-000000000007', 'preco-unico-degustacao',
  '{}', 'EXECUTED', 'org.manage', 'HIGH', false, 'USER_REQUEST', '{}');
insert into private.eva_clinic_degustacoes(id, empresa_id, product_id, client_id, status, kind, consultations_granted, days_granted,
  phone_sha256, cpf_sha256, granted_via, granted_by_ref, reason, grant_command_id, portal_activated_at, ends_at)
values ('e1a00000-0000-4000-8000-000000000007', 'e1100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
  'e1600000-0000-4000-8000-000000000007', 'ATIVA', 'CONSULTA', 1, 30, repeat('a', 64), repeat('b', 64), 'PORTAL',
  'patient:sintetico', 'Teste grátis do cadastro', 'e1500000-0000-4000-8000-000000000001',
  now() - interval '1 day', now() + interval '29 days');
-- Três pedidos da paciente em degustação, todos no prazo.
insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key, status)
select ('e1700000-0000-4000-8000-00000000000' || n)::uuid, 'e1100000-0000-4000-8000-000000000001',
       current_setting('test.product')::uuid, 'e1600000-0000-4000-8000-000000000007', '8',
       current_date + 2 + n, '10:00', 'preco-unico-' || n, 'preco-unico-' || n, 'AVAILABILITY_CONFIRMED'
  from generate_series(1, 3) n;
create function pg_temp.gate(p_n int) returns jsonb language sql as $$
  select public.eva_clinic_paid_consultation_gate(('e1700000-0000-4000-8000-00000000000' || p_n)::uuid, 'Cardiologia') $$;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(pg_temp.gate(1) - 'quoted',
  '{"required":false,"paid":false,"free":true,"freeReason":"DEGUSTACAO","lsxTag":"TRIAL","externalEffects":false}'::jsonb,
  'degustação: a 1ª consulta é grátis e vai para a LSX com a tag Degustação');
select extensions.is(pg_temp.gate(3) ->> 'free', 'true', 'outro pedido ainda não confirmado também vê a consulta grátis');
reset role;
select extensions.is((select count(*)::int from private.eva_clinic_degustacao_consultas where released_at is null), 2,
  'as duas reservas ficam registradas');

-- A 1ª é confirmada (COMMIT_PENDING → CONFIRMED): a consulta grátis é dela.
update public.eva_clinic_appointment_requests set status = 'COMMIT_PENDING' where id = 'e1700000-0000-4000-8000-000000000001';
update public.eva_clinic_appointment_requests set status = 'CONFIRMED' where id = 'e1700000-0000-4000-8000-000000000001';
-- A outra tenta confirmar grátis depois: o banco para a confirmação.
select extensions.throws_ok(
  $$update public.eva_clinic_appointment_requests set status = 'COMMIT_PENDING' where id = 'e1700000-0000-4000-8000-000000000003'$$,
  '40001', 'clinic_degustacao_consultation_unavailable', 'a consulta grátis já usada não confirma um 2º pedido');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(pg_temp.gate(2), '{"required":true,"paid":false,"quoted":true,"externalEffects":false}'::jsonb,
  'degustação: a 2ª consulta paga');
select extensions.is(pg_temp.gate(3) ->> 'required', 'true', 'o pedido que perdeu a vaga grátis passa a pagar');
select extensions.is(pg_temp.gate(1) ->> 'free', 'true', 'a 1ª, já confirmada, continua grátis');
reset role;
select extensions.is((select release_reason from private.eva_clinic_degustacao_consultas
  where request_id = 'e1700000-0000-4000-8000-000000000003'), 'not_eligible', 'a reserva perdida é liberada, não apagada');
select extensions.is(
  private.eva_clinic_paid_consultation_price('e1100000-0000-4000-8000-000000000001', current_setting('test.product')::uuid,
    'e1600000-0000-4000-8000-000000000007', 'Cardiologia') ->> 'amountCents',
  '14990', 'a 2ª consulta da degustação é pelo preço cheio');

-- Até o horário da consulta a degustação segue viva (tag na LSX) e o pronto atendimento grátis
-- fica bloqueado; depois do horário ela conta como usada.
select extensions.is(private.eva_clinic_degustacao_used(
  (select d from private.eva_clinic_degustacoes d where d.id = 'e1a00000-0000-4000-8000-000000000007')), 0,
  'consulta futura ainda não conta como usada');
select extensions.ok(private.eva_clinic_degustacao_live(
  (select d from private.eva_clinic_degustacoes d where d.id = 'e1a00000-0000-4000-8000-000000000007')),
  'a degustação continua viva até a consulta');
select extensions.is(private.eva_clinic_degustacao_agendadas_pendentes('e1a00000-0000-4000-8000-000000000007', null), 1,
  'a consulta grátis marcada bloqueia o pronto atendimento grátis');
update private.eva_clinic_degustacao_consultas set scheduled_at = now() - interval '1 hour'
 where request_id = 'e1700000-0000-4000-8000-000000000001';
select extensions.is(private.eva_clinic_degustacao_used(
  (select d from private.eva_clinic_degustacoes d where d.id = 'e1a00000-0000-4000-8000-000000000007')), 1,
  'depois do horário a consulta grátis conta como usada');
select extensions.ok(not private.eva_clinic_degustacao_live(
  (select d from private.eva_clinic_degustacoes d where d.id = 'e1a00000-0000-4000-8000-000000000007')),
  'e a degustação acaba (o agendador encerra e a LSX inativa como hoje)');

-- Recusada pela clínica: a reserva é liberada.
update public.eva_clinic_appointment_requests set status = 'REJECTED' where id = 'e1700000-0000-4000-8000-000000000003';

-- Flag desligada: o portão segue como hoje e não grava reserva.
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'e1100000-0000-4000-8000-000000000001' and flag_key = 'eva.clinic_paid_consultation';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(pg_temp.gate(2), '{"required":false,"paid":false,"externalEffects":false}'::jsonb,
  'flag desligada: nada muda');
reset role;

-- ── 3. Agentes e oferta financeira ─────────────────────────────────────────────────────────
select extensions.is(
  private.eva_preco_unico_pricing_rules('[{"label":"Consultas com especialista","promo_price":99,"original_price":149,"specialty_ids":[]},{"label":"Psicologo e Nutricionista","promo_price":49.9,"original_price":99,"specialty_ids":[]}]'),
  '[{"label":"Consultas com especialista","promo_price":99.90,"original_price":149.90,"specialty_ids":[]},{"label":"Psicologo e Nutricionista","promo_price":49.90,"original_price":75.00,"specialty_ids":[]}]'::jsonb,
  'agente: valores da tabela única');
select extensions.is((select count(*)::int from public.agent_clinic_config
  where pricing_rules is distinct from private.eva_preco_unico_pricing_rules(pricing_rules)), 0,
  'nenhum agente fora da tabela única');
select extensions.is(
  (select column_default from information_schema.columns
    where table_schema = 'public' and table_name = 'agent_clinic_config' and column_name = 'pricing_rules')::text like '%75.00%',
  true, 'agente novo já nasce com a tabela única');

insert into public.eva_finance_offers(id, empresa_id, name, billing_interval, amount_cents, active, legacy_source, legacy_id) values
  ('e1800000-0000-4000-8000-000000000001', 'e1100000-0000-4000-8000-000000000001', 'Consulta medica', 'monthly', 14990, true, 'gestor_clinica_catalog', 'consulta_medica'),
  ('e1800000-0000-4000-8000-000000000002', 'e1100000-0000-4000-8000-000000000001', 'Psicologo', 'monthly', 9900, true, 'gestor_clinica_catalog', 'psicologo'),
  ('e1800000-0000-4000-8000-000000000003', 'e1100000-0000-4000-8000-000000000001', 'Nutricionista', 'monthly', 9900, true, 'gestor_clinica_catalog', 'nutricionista');
select extensions.is(private.eva_preco_unico_ofertas('e1100000-0000-4000-8000-000000000001'), 3, 'as três ofertas são corrigidas');
select extensions.is(
  (select jsonb_object_agg(legacy_id, jsonb_build_array(amount_cents, billing_interval, active))
     from public.eva_finance_offers where empresa_id = 'e1100000-0000-4000-8000-000000000001'),
  '{"consulta_medica":[14990,"one_time",false],"psicologo":[7500,"one_time",false],"nutricionista":[7500,"one_time",false]}'::jsonb,
  'oferta financeira: preço cheio da tabela única, cobrança única e pausada até nova liberação');
select extensions.is(
  (select count(*)::int from public.eva_event_ledger
    where empresa_id = 'e1100000-0000-4000-8000-000000000001' and event_type = 'finance.mobimedical.offer.paused'
      and payload #>> '{before,billingInterval}' = 'monthly' and payload #>> '{after,billingInterval}' = 'one_time'),
  3, 'o antes e o depois ficam no histórico');
select extensions.is(private.eva_preco_unico_ofertas('e1100000-0000-4000-8000-000000000001'), 0, 'rodar de novo não muda nada');
select extensions.is(
  (select count(*)::int from public.eva_finance_offers
    where legacy_source = 'gestor_clinica_catalog' and legacy_id in ('consulta_medica', 'psicologo', 'nutricionista')
      and billing_interval <> 'one_time'), 0, 'nenhuma oferta de consulta mensal no banco');

-- ── 4. Acessos ─────────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_table_privilege('service_role', 'private.eva_clinic_degustacao_consultas', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_clinic_degustacao_consultas', 'SELECT')
  and not has_function_privilege('authenticated', 'private.eva_clinic_consultation_subscriber(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_paid_consultation_gate(uuid,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_clinic_paid_consultation_gate(uuid,text)', 'EXECUTE'),
  'reserva privada; portão só para service_role');
select extensions.ok(
  pg_get_functiondef('public.eva_clinic_paid_consultation_context(uuid)'::regprocedure) like '%r.product_id,r.beneficiary_client_id%'
  and pg_get_functiondef('public.eva_clinic_paid_consultation_request(uuid,bigint,text)'::regprocedure) like '%patient_consultation_free%',
  'contexto e pedido do paciente usam o preço novo e não cobram a consulta grátis');
select extensions.is((select count(*)::int from pg_proc where proname = 'eva_preco_unico_patch'), 0, 'o remendo temporário foi removido');

select * from extensions.finish();
rollback;
