-- 20261106160000_eva_clinic_session_package: flag desligada, preço congelado, crédito conta como
-- pago no portão, gasto só no CONFIRMED, recusa devolve, 12 meses, crédito preso à regra de preço,
-- carrinho com um horário por sessão, pagamento parcial sem crédito, dependente usa,
-- reembolso só do não agendado, cancelamento com 24 h devolve crédito na hora, falta consome,
-- estorno antes de a parcela virar paga, carrinho com uma só especialidade, acessos.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, PIX ou consulta real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into public.crm_empresas(id, name, slug, active) values
  ('f9100000-0000-4000-8000-000000000001', 'Pacote sessões fixture', 'pacote-sessoes-fixture', true);
insert into auth.users(id, email) values ('f9000000-0000-4000-8000-000000000001', 'pacote-sessoes@example.invalid');
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('f9900000-0000-4000-8000-000000000001', 'Funil', 'f9000000-0000-4000-8000-000000000001', 0,
   'f9100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('f9910000-0000-4000-8000-000000000001', 'f9900000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'f9100000-0000-4000-8000-000000000001');
-- 1 titular, 2 dependente, 3 pessoa sem vínculo.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number)
select ('f9600000-0000-4000-8000-00000000000' || n)::uuid, 'f9100000-0000-4000-8000-000000000001',
       'f9900000-0000-4000-8000-000000000001', 'f9910000-0000-4000-8000-000000000001', 'Paciente ' || n, '554198888700' || n
  from generate_series(1, 3) n;
insert into public.eva_products(id, code, name, status, launch_mode)
values ('f9200000-0000-4000-8000-000000000001', 'PACOTE-SESSOES-PROOF', 'Pacote sessões proof', 'active', 'internal');
insert into public.eva_client_relationships(empresa_id, product_id, responsible_client_id, beneficiary_client_id, relationship_type)
values ('f9100000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000001',
        'f9600000-0000-4000-8000-000000000001', 'f9600000-0000-4000-8000-000000000002', 'DEPENDENT');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, legacy_source, legacy_id)
values ('f9400000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000001', 'person',
        'Titular Sintetico', '52998224725', 'pacote-sessoes-test', 'c1');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id)
values ('f9500000-0000-4000-8000-000000000001', 'f9100000-0000-4000-8000-000000000001',
        'f9400000-0000-4000-8000-000000000001', 'PACOTE-1', 'active', 3990, 'pacote-sessoes-test', 'k1');

-- Pacote de 4 sessões a R$49,90, aguardando pagamento; um segundo, vencido sem pagar.
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
select ('f9700000-0000-4000-8000-00000000000' || n)::uuid, 'f9100000-0000-4000-8000-000000000001',
       'f9500000-0000-4000-8000-000000000001', 310000 + n, (now() at time zone 'America/Sao_Paulo')::date, 19960, 'pending',
       'eva_clinic_paid_consultation', 'session-package:p' || n
  from generate_series(1, 2) n;
insert into private.eva_clinic_session_packages(id, empresa_id, product_id, contract_id, installment_id, holder_client_id, sessions,
  specialty_name, unit_cents, total_cents, price_rule, subscriber, due_date, expires_on, requested_by, status)
select ('f9800000-0000-4000-8000-00000000000' || n)::uuid, 'f9100000-0000-4000-8000-000000000001',
       'f9200000-0000-4000-8000-000000000001', 'f9500000-0000-4000-8000-000000000001',
       ('f9700000-0000-4000-8000-00000000000' || n)::uuid, 'f9600000-0000-4000-8000-000000000001', 4, 'Psicologia', 4990, 19960,
       'PSICOLOGIA_NUTRICAO', true, (now() at time zone 'America/Sao_Paulo')::date, (now() at time zone 'America/Sao_Paulo')::date + 1,
       'f9000000-0000-4000-8000-000000000001', case when n = 1 then 'AWAITING_PAYMENT' else 'EXPIRED' end
  from generate_series(1, 2) n;

-- Pedidos: 1 psicologia (titular), 2 psicologia (dependente), 3 psiquiatria, 4 terceiro,
-- 5 recusado, 6 horário depois da validade, 7 a menos de 24 h, 8 falta, 9 corrida, 10 incerto,
-- 11 retorno grátis.
insert into public.eva_clinic_appointment_requests(id, empresa_id, product_id, beneficiary_client_id,
  requested_specialty, requested_date, requested_time, logical_key, idempotency_key, status, created_by)
select ('f9300000-0000-4000-8000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'f9100000-0000-4000-8000-000000000001',
       'f9200000-0000-4000-8000-000000000001',
       ('f9600000-0000-4000-8000-00000000000' || case n when 2 then 2 when 4 then 3 else 1 end)::uuid, '8',
       (now() at time zone 'America/Sao_Paulo')::date + case n when 6 then 500 when 7 then 0 else 5 end,
       to_char((now() at time zone 'America/Sao_Paulo') + interval '2 hours', 'HH24:MI'),
       'pacote-sessoes-' || n, 'pacote-sessoes-' || n, 'AVAILABILITY_CONFIRMED',
       'f9000000-0000-4000-8000-000000000001'
  from generate_series(1, 11) n;

create function pg_temp.gate(p_request uuid, p_name text) returns jsonb language plpgsql as $$
declare v jsonb; v_claims text := current_setting('request.jwt.claims', true);
begin
 set local role service_role;
 perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
 v := public.eva_clinic_paid_consultation_gate(p_request, p_name);
 reset role;
 perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
 return v;
end; $$;
create function pg_temp.available() returns integer language sql as $$
 select private.eva_clinic_session_available(p) from private.eva_clinic_session_packages p
  where p.id = 'f9800000-0000-4000-8000-000000000001';
$$;
-- Carrinho sintético: n horários do titular em dias diferentes.
create function pg_temp.cart(p_n integer) returns jsonb language sql as $$
 select jsonb_agg(jsonb_build_object('beneficiaryClientId', 'f9600000-0000-4000-8000-000000000001', 'specialty', '8',
   'date', ((now() at time zone 'America/Sao_Paulo')::date + 5 + n)::text, 'time', '10:00', 'doctor', null) order by n)
 from generate_series(1, p_n) n;
$$;
create function pg_temp.status_to(p_request uuid, p_status text) returns void language sql as $$
 update public.eva_clinic_appointment_requests set status = p_status where id = p_request;
$$;

-- ── 1. Flag e acessos ───────────────────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.clinic_session_package'),
  false, 'a flag nasce desligada');
select extensions.ok(
  not has_table_privilege('authenticated', 'private.eva_clinic_session_packages', 'SELECT')
  and not has_table_privilege('authenticated', 'private.eva_clinic_session_ledger', 'SELECT')
  and not has_table_privilege('service_role', 'private.eva_clinic_session_uses', 'SELECT'),
  'tabelas privadas sem acesso direto');
select extensions.ok(
  (select bool_and(c.relrowsecurity) from pg_class c
    where c.oid in ('private.eva_clinic_session_packages'::regclass, 'private.eva_clinic_session_uses'::regclass,
                    'private.eva_clinic_session_ledger'::regclass, 'private.eva_clinic_session_slots'::regclass)),
  'RLS ligada nas quatro tabelas');
select extensions.ok(
  has_function_privilege('authenticated', 'public.eva_clinic_session_package_context(text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_clinic_session_package_request(integer,bigint,text,text,jsonb)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_clinic_session_slot_request(uuid)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_clinic_session_package_refund(uuid,integer,text)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_clinic_session_cancel(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_session_package_context(text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_session_package_request(integer,bigint,text,text,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_session_slot_request(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_clinic_session_cancel(uuid)', 'EXECUTE'),
  'RPCs só para o paciente autenticado');
select extensions.ok(
  has_function_privilege('service_role', 'public.eva_clinic_session_package_charge_claim(uuid,jsonb)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_clinic_session_package_charge_claim(uuid,jsonb)', 'EXECUTE'),
  'claim só para service_role');

-- ── 2. Pagamento: crédito entra com 12 meses; preço fica o da compra ────────────────────────
update public.eva_finance_installments set status = 'paid' where id = 'f9700000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.available(), 4, 'parcela paga: 4 créditos');
select extensions.is(
  (select (credits_expire_at = paid_at + interval '12 months') from private.eva_clinic_session_packages
    where id = 'f9800000-0000-4000-8000-000000000001'), true, 'crédito vale 12 meses');
update private.eva_consultation_price_rules set subscriber_cents = 5990 where rule_code = 'PSICOLOGIA_NUTRICAO';
select extensions.is(
  (select unit_cents from private.eva_clinic_session_packages where id = 'f9800000-0000-4000-8000-000000000001'),
  4990::bigint, 'preço congelado: a tabela mudou, o pacote não');
update private.eva_consultation_price_rules set subscriber_cents = 4990 where rule_code = 'PSICOLOGIA_NUTRICAO';
update public.eva_finance_installments set status = 'paid' where id = 'f9700000-0000-4000-8000-000000000002';
select extensions.is(
  (select status || ':' || review_reason from private.eva_clinic_session_packages where id = 'f9800000-0000-4000-8000-000000000002'),
  'REVIEW:paid_after_close', 'pago depois do prazo: revisão, sem crédito');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where entity_id = 'f9800000-0000-4000-8000-000000000002' and issue_code = 'clinic_session_refund_required'),
  1, 'pago depois do prazo: pendência de estorno');

-- ── 3. Flag desligada: o portão não usa crédito ─────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9100000-0000-4000-8000-000000000001', 'eva.clinic_paid_consultation', true);
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000004', 'Psicologia'),
  '{"required":true,"paid":false,"quoted":true,"externalEffects":false}'::jsonb,
  'flag desligada e sem pacote: portão igual ao de antes');
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000001', 'Psicologia') ->> 'credit',
  'true', 'flag desligada: quem já pagou segue usando o crédito');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f9100000-0000-4000-8000-000000000001', 'eva.clinic_session_package', true);

-- ── 4. Portão: crédito conta como pago, só Psicologia, dependente usa ───────────────────────
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000001', 'Psicologia'),
  '{"required":true,"paid":true,"credit":true,"quoted":true,"externalEffects":false}'::jsonb,
  'com crédito: portão libera como pago');
select extensions.is(pg_temp.available(), 4, 'o portão não gasta crédito');
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000002', 'Psicologia Infantil') ->> 'credit',
  'true', 'dependente do mesmo titular usa o crédito');
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000003', 'Psiquiatria') ->> 'paid',
  'false', 'crédito de Psicologia não paga Psiquiatria');
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000004', 'Psicologia') ->> 'paid',
  'false', 'quem não é titular nem dependente não usa');
select extensions.is(
  pg_temp.gate('f9300000-0000-4000-8000-000000000006', 'Psicologia') ->> 'paid',
  'false', 'horário depois da validade não usa crédito');

-- ── 5. Só gasta quando a LSX confirma ───────────────────────────────────────────────────────
select pg_temp.status_to('f9300000-0000-4000-8000-000000000001', 'COMMIT_PENDING');
select extensions.is(pg_temp.available(), 3, 'reserva prende o crédito');
select extensions.is(
  (select coalesce(sum(delta), 0)::int from private.eva_clinic_session_ledger
    where package_id = 'f9800000-0000-4000-8000-000000000001'),
  4, 'reserva não gasta: o extrato segue em 4');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000001', 'CONFIRMED');
select extensions.is(
  (select coalesce(sum(delta), 0)::int from private.eva_clinic_session_ledger
    where package_id = 'f9800000-0000-4000-8000-000000000001'),
  3, 'LSX confirmou: crédito gasto');
select extensions.is(pg_temp.available(), 3, 'saldo livre depois de confirmar');

select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000005', 'Psicologia') ->> 'credit', 'true', 'pedido 5 usa crédito');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000005', 'COMMIT_PENDING');
select extensions.is(pg_temp.available(), 2, 'pedido 5 preso');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000005', 'REJECTED');
select extensions.is(pg_temp.available(), 3, 'LSX recusou: crédito volta');
select extensions.is(
  (select status from private.eva_clinic_session_uses where request_id = 'f9300000-0000-4000-8000-000000000005'),
  'RELEASED', 'recusa libera o uso');

-- ── 6. Paciente logado ──────────────────────────────────────────────────────────────────────
-- A prova do BFF tem teste próprio; aqui ela é trocada dentro da transação (rollback desfaz) para
-- exercer as RPCs de verdade.
create or replace function private.eva_patient_auth_session_allowed() returns boolean
 language sql stable set search_path='' as $$ select true $$;
create or replace function private.eva_patient_principal_mutation_allowed(p_user uuid) returns boolean
 language sql stable set search_path='' as $$ select true $$;
create or replace function private.eva_patient_plan_scope(p_user uuid, p_materialize boolean default false) returns jsonb
 language sql stable set search_path='' as $$ select jsonb_build_object('empresaId','f9100000-0000-4000-8000-000000000001',
  'productId','f9200000-0000-4000-8000-000000000001','clientId','f9600000-0000-4000-8000-000000000001') $$;
create or replace function private.eva_patient_contract_holder(p_contract_id uuid) returns public.eva_finance_contracts
 language sql stable set search_path='' as $$ select c from public.eva_finance_contracts c where c.id=p_contract_id $$;
select set_config('request.jwt.claims', '{"sub":"f9000000-0000-4000-8000-000000000001","role":"authenticated"}', true);

-- Compra: N × preço, um PIX só, na mesma fila; só 1, 4, 8 ou 12.
create or replace function private.eva_clinic_consultation_subscriber(p_empresa_id uuid, p_product_id uuid, p_client_id uuid) returns text
 language sql stable set search_path='' as $$ select 'PAGANTE'::text $$;
create or replace function private.eva_clinic_paid_consultation_contract(p_empresa_id uuid, p_client_id uuid) returns uuid
 language sql stable set search_path='' as $$ select 'f9500000-0000-4000-8000-000000000001'::uuid $$;
alter table private.eva_patient_plan_subscriptions drop constraint eva_patient_plan_subscriptions_intent_id_fkey;
insert into private.eva_patient_plan_subscriptions(id, contract_id, intent_id, empresa_id, product_id, actor_user_id,
  external_reference, amount_cents, first_due_date, account_ref, status)
values ('f9a00000-0000-4000-8000-000000000001', 'f9500000-0000-4000-8000-000000000001', gen_random_uuid(),
  'f9100000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000001', 'f9000000-0000-4000-8000-000000000001',
  'pacote-sessoes-sub', 3990, current_date, 'conta-teste', 'CREATED');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(13, 64870, 'chave-compra-00000001', 'Psicologia', pg_temp.cart(13))$$,
  '22023', 'patient_session_package_invalid', 'no máximo 12 sessões');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(2, 9980, 'chave-compra-00000011', 'Psicologia', pg_temp.cart(1))$$,
  '22023', 'patient_session_package_invalid', 'um horário para cada sessão');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(2, 9980, 'chave-compra-00000012', 'Psicologia', pg_temp.cart(1) || pg_temp.cart(1))$$,
  '22023', 'patient_session_package_invalid', 'horário repetido no carrinho: recusado');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(2, 9980, 'chave-compra-00000017', 'Psicologia',
    jsonb_set(pg_temp.cart(2), '{0,specialty}', '"9"'))$$,
  '22023', 'patient_session_package_invalid', 'especialidades diferentes no mesmo carrinho: recusado');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(1, 4990, 'chave-compra-00000013', 'Cardiologia', pg_temp.cart(1))$$,
  '22023', 'patient_session_package_invalid', 'fora da Saúde mental: recusado');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(8, 1, 'chave-compra-00000002', 'Psicologia', pg_temp.cart(8))$$,
  '40001', 'patient_session_package_quote_changed', 'valor diferente de N × preço: recusado');
select extensions.is(
  public.eva_clinic_session_package_request(8, 39920, 'chave-compra-00000003', 'Psicologia', pg_temp.cart(8)) ->> 'totalCents',
  '39920', 'compra: 8 × R$49,90');
select extensions.is(
  (select count(*)::int from private.eva_finance_contract_provider_charges g
    join private.eva_clinic_session_packages p on p.installment_id = g.installment_id
    where p.sessions = 8 and g.kind = 'CLINIC_CONSULTATION' and g.amount_cents = 39920),
  1, 'compra: um PIX só, na mesma fila');
select extensions.is(
  public.eva_clinic_session_package_request(8, 39920, 'chave-compra-00000004', 'Psicologia', pg_temp.cart(8)) ->> 'replayed',
  'true', 'mesmo carrinho de novo: o mesmo PIX, nunca um segundo');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(8, 39920, 'chave-compra-00000014', 'Psicologia',
    jsonb_set(pg_temp.cart(8), '{0,time}', '"11:00"'))$$,
  '42501', 'patient_session_package_pending', 'mesmo valor com outro horário: não reaproveita o PIX');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(4, 19960, 'chave-compra-00000005', 'Psicologia', pg_temp.cart(4))$$,
  '42501', 'patient_session_package_pending', 'outro pacote com PIX aberto: recusado');

-- ── 7. Reembolso em dinheiro só do não agendado ─────────────────────────────────────────────
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_refund('f9800000-0000-4000-8000-000000000001', 4, 'chave-reembolso-000001')$$,
  '42501', 'patient_session_package_refund_unavailable', 'reembolso além do crédito livre: recusado');
select extensions.is(
  public.eva_clinic_session_package_refund('f9800000-0000-4000-8000-000000000001', 1, 'chave-reembolso-000002') ->> 'refundCents',
  '4990', 'reembolso pelo preço congelado');
select extensions.is(pg_temp.available(), 2, 'reembolso sai do saldo');
select extensions.is(
  public.eva_clinic_session_package_refund('f9800000-0000-4000-8000-000000000001', 1, 'chave-reembolso-000002') ->> 'replayed',
  'true', 'mesma chave: não reembolsa de novo');
select extensions.is(pg_temp.available(), 2, 'repetição não mexe no saldo');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues where issue_code = 'clinic_session_refund_required'
    and entity_type = 'patient.clinic.session_ledger'),
  1, 'reembolso abre a pendência de estorno');

-- ── 8. Cancelamento e falta ─────────────────────────────────────────────────────────────────
-- Pedido 7: confirmado a menos de 24 h. Sem crédito de volta.
select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000007', 'Psicologia') ->> 'credit', 'true', 'pedido 7 usa crédito');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000007', 'COMMIT_PENDING');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000007', 'CONFIRMED');
select extensions.is(pg_temp.available(), 1, 'pedido 7 gasto');
select extensions.throws_ok(
  $$select public.eva_clinic_session_cancel('f9300000-0000-4000-8000-000000000007')$$,
  '42501', 'patient_session_cancel_too_late', 'menos de 24 h: não devolve');
select extensions.is(pg_temp.available(), 1, 'menos de 24 h: crédito segue gasto');
-- Pedido 1: confirmado com 5 dias de antecedência. Crédito de volta na hora, nunca dinheiro.
select extensions.is(
  public.eva_clinic_session_cancel('f9300000-0000-4000-8000-000000000001'),
  '{"cancelled":true,"creditRestored":true,"refundCents":0,"externalEffects":false}'::jsonb,
  '24 h de antecedência: sem dinheiro, crédito de volta');
select extensions.is(pg_temp.available(), 2, 'o crédito volta na hora, sem esperar a agenda da clínica');
select extensions.is(
  (select status from private.eva_clinic_session_uses where request_id = 'f9300000-0000-4000-8000-000000000001'),
  'RESTORED', 'uso restaurado no cancelamento');
select extensions.is(
  (select status from public.eva_clinic_appointment_requests where id = 'f9300000-0000-4000-8000-000000000001'),
  'CANCELLED', 'pedido cancelado não segue como confirmado');
select extensions.is(
  (select logical_key <> 'pacote-sessoes-1' and idempotency_key <> 'pacote-sessoes-1' from public.eva_clinic_appointment_requests
    where id = 'f9300000-0000-4000-8000-000000000001'),
  true, 'chaves liberadas para pedir o mesmo horário de novo');
select extensions.is(
  public.eva_clinic_session_cancel('f9300000-0000-4000-8000-000000000001') ->> 'replayed',
  'true', 'cancelar de novo não dá segundo crédito');
select extensions.is(pg_temp.available(), 2, 'repetição não mexe no saldo');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where entity_id = 'f9300000-0000-4000-8000-000000000001' and issue_code = 'clinic_session_lsx_cancel_required'),
  1, 'cancelamento pede tirar a sessão da agenda da clínica');
select extensions.throws_ok(
  $$select public.eva_clinic_session_reconcile('f9300000-0000-4000-8000-000000000001', 'LSX_CANCELLED')$$,
  '42501', 'clinic_session_reconcile_denied', 'conciliação só para a equipe');
create or replace function private.eva_has_capability(p_empresa_id uuid, p_capability text, p_user_id uuid default auth.uid()) returns boolean
 language sql stable set search_path='' as $$ select true $$;
select extensions.is(
  public.eva_clinic_session_reconcile('f9300000-0000-4000-8000-000000000001', 'LSX_CANCELLED') ->> 'reconciled',
  'true', 'equipe baixa a pendência de tirar da agenda');
select extensions.is(
  (select status from public.eva_data_quality_issues
    where entity_id = 'f9300000-0000-4000-8000-000000000001' and issue_code = 'clinic_session_lsx_cancel_required'),
  'RESOLVED', 'pendência de agenda baixada');
select extensions.is(pg_temp.available(), 2, 'a baixa não mexe no saldo');
select extensions.is(
  public.eva_clinic_session_reconcile('f9300000-0000-4000-8000-000000000001', 'LSX_CANCELLED') ->> 'replayed',
  'true', 'baixar de novo não dá segundo crédito');
select extensions.is(pg_temp.available(), 2, 'repetição da baixa não mexe no saldo');
select extensions.throws_ok(
  $$select public.eva_clinic_session_reconcile('f9300000-0000-4000-8000-000000000007', 'LSX_CANCELLED')$$,
  '22023', 'clinic_session_reconcile_invalid', 'LSX_CANCELLED só para sessão cancelada pelo paciente');

-- Bug 1: crédito de sessão agendada e cancelada nunca vira dinheiro.
select extensions.is(
  (select private.eva_clinic_session_refundable(p) from private.eva_clinic_session_packages p
    where p.id = 'f9800000-0000-4000-8000-000000000001'),
  1, 'reembolsável exclui o crédito restaurado');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_refund('f9800000-0000-4000-8000-000000000001', 2, 'chave-reembolso-000003')$$,
  '42501', 'patient_session_package_refund_unavailable', 'reembolso não alcança o crédito restaurado');
-- Falta: a sessão passa sem cancelar e nada devolve o crédito.
select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000008', 'Psicologia') ->> 'credit', 'true', 'pedido 8 usa crédito');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000008', 'COMMIT_PENDING');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000008', 'CONFIRMED');
update private.eva_clinic_session_uses set scheduled_at = now() - interval '1 day'
 where request_id = 'f9300000-0000-4000-8000-000000000008';
select extensions.is(pg_temp.available(), 1, 'falta sem aviso: crédito segue consumido');
select extensions.is(
  (select from_restored from private.eva_clinic_session_ledger
    where request_id = 'f9300000-0000-4000-8000-000000000008' and kind = 'CONSUME'),
  true, 'a próxima sessão gasta primeiro o crédito restaurado');
select extensions.is(
  (select private.eva_clinic_session_refundable(p) from private.eva_clinic_session_packages p
    where p.id = 'f9800000-0000-4000-8000-000000000001'),
  1, 'o crédito comprado segue reembolsável');
select extensions.throws_ok(
  $$select public.eva_clinic_session_cancel('f9300000-0000-4000-8000-000000000008')$$,
  '42501', 'patient_session_cancel_too_late', 'depois do horário: não devolve');

-- ── 9. Corrida, resultado incerto e retorno grátis ──────────────────────────────────────────
-- Bug 2: outro portão soltou o crédito depois deste liberar; a confirmação não pode passar de graça.
select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000009', 'Psicologia') ->> 'credit', 'true', 'pedido 9 usa crédito');
update private.eva_clinic_session_uses set status = 'RELEASED' where request_id = 'f9300000-0000-4000-8000-000000000009';
select extensions.throws_ok(
  $$select pg_temp.status_to('f9300000-0000-4000-8000-000000000009', 'COMMIT_PENDING')$$,
  '40001', 'clinic_session_credit_unavailable', 'uso solto sem pagamento: confirmação para');
select extensions.is(
  (select status from public.eva_clinic_appointment_requests where id = 'f9300000-0000-4000-8000-000000000009'),
  'AVAILABILITY_CONFIRMED', 'pedido segue sem confirmar');

select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000010', 'Psicologia') ->> 'credit', 'true', 'pedido 10 usa crédito');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000010', 'COMMIT_PENDING');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000010', 'UNKNOWN');
select extensions.is(pg_temp.available(), 0, 'resultado incerto: crédito preso');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues
    where entity_id = 'f9300000-0000-4000-8000-000000000010' and issue_code = 'clinic_session_reconcile_required' and status = 'OPEN'),
  1, 'resultado incerto: pendência aberta');
select extensions.throws_ok(
  $$select public.eva_clinic_session_reconcile('f9300000-0000-4000-8000-000000000010', 'CONFIRMED')$$,
  '22023', 'clinic_session_reconcile_invalid', 'confirmar exige a referência da clínica');
select extensions.is(
  public.eva_clinic_session_reconcile('f9300000-0000-4000-8000-000000000010', 'REJECTED') ->> 'outcome',
  'REJECTED', 'equipe concilia como recusada');
select extensions.is(pg_temp.available(), 1, 'conciliado como recusado: crédito volta');
select extensions.is(
  (select status from public.eva_data_quality_issues
    where entity_id = 'f9300000-0000-4000-8000-000000000010' and issue_code = 'clinic_session_reconcile_required'),
  'RESOLVED', 'conciliação baixa a pendência');

select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000011', 'Psicologia') ->> 'credit', 'true', 'pedido 11 usa crédito');
alter table private.eva_clinic_degustacao_consultas drop constraint eva_clinic_degustacao_consultas_degustacao_id_fkey;
create or replace function private.eva_clinic_degustacao_free_for(r public.eva_clinic_appointment_requests) returns uuid
 language sql stable set search_path='' as $$ select 'f9b00000-0000-4000-8000-000000000001'::uuid $$;
select extensions.is(pg_temp.gate('f9300000-0000-4000-8000-000000000011', 'Psicologia') ->> 'free', 'true', 'virou retorno grátis');
select extensions.is(
  (select status from private.eva_clinic_session_uses where request_id = 'f9300000-0000-4000-8000-000000000011'),
  'RELEASED', 'retorno grátis solta o crédito escolhido');
select pg_temp.status_to('f9300000-0000-4000-8000-000000000011', 'COMMIT_PENDING');
select extensions.is(pg_temp.available(), 1, 'retorno grátis não gasta crédito');

-- ── 10. Estorno do pagamento ─────────────────────────────────────────────────────────────────
update public.eva_finance_installments set status = 'paid'
 where id = (select installment_id from private.eva_clinic_session_packages where sessions = 8);
select extensions.is(
  (select private.eva_clinic_session_available(p) from private.eva_clinic_session_packages p where p.sessions = 8),
  8, 'pacote de 8 pago');
update public.eva_finance_installments set status = 'refunded'
 where id = (select installment_id from private.eva_clinic_session_packages where sessions = 8);
select extensions.is(
  (select status || ':' || review_reason from private.eva_clinic_session_packages where sessions = 8),
  'REVIEW:payment_reversed', 'estorno: pacote em revisão');
select extensions.is(
  (select private.eva_clinic_session_available(p) from private.eva_clinic_session_packages p where p.sessions = 8),
  0, 'estorno: crédito sai do saldo');
select extensions.is(
  (select coalesce(sum(l.delta), 0)::int from private.eva_clinic_session_ledger l
    join private.eva_clinic_session_packages p on p.id = l.package_id where p.sessions = 8),
  0, 'estorno: extrato zerado');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues where issue_code = 'clinic_session_payment_reversed'),
  1, 'estorno: pendência para a equipe');

-- Chargeback não mexe na parcela paga: a retirada sai do evento do Asaas.
select extensions.is(
  public.eva_clinic_session_package_request(12, 59880, 'chave-compra-00000006', 'Psicologia', pg_temp.cart(12)) ->> 'totalCents',
  '59880', 'compra de 12');
update public.eva_finance_installments set status = 'paid'
 where id = (select installment_id from private.eva_clinic_session_packages where sessions = 12);
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
select 'f9100000-0000-4000-8000-000000000001', 'conta-teste', 'evento-chargeback',
       jsonb_build_object('eventType', 'PAYMENT_CHARGEBACK_REQUESTED', 'externalReference', 'eva-contract-charge:' || installment_id::text)
  from private.eva_clinic_session_packages where sessions = 12;
select extensions.is(
  (select status || ':' || review_reason from private.eva_clinic_session_packages where sessions = 12),
  'REVIEW:payment_reversed', 'chargeback: pacote em revisão');
select extensions.is(
  (select private.eva_clinic_session_available(p) from private.eva_clinic_session_packages p where p.sessions = 12),
  0, 'chargeback: crédito sai do saldo');

-- Carrinho: o pedido só nasce depois do pagamento, e a Psiquiatria tem o preço dela.
select extensions.is(
  (public.eva_clinic_session_package_context('Psiquiatria') ->> 'unitCents')::bigint,
  (private.eva_clinic_paid_consultation_price('f9100000-0000-4000-8000-000000000001', 'f9200000-0000-4000-8000-000000000001',
    'f9600000-0000-4000-8000-000000000001', 'Psiquiatria') ->> 'amountCents')::bigint,
  'contexto: preço da especialidade escolhida');
select extensions.is(
  jsonb_array_length(public.eva_clinic_session_package_context() -> 'options'),
  12, 'contexto: o servidor decide o total de 1 a 12');
select extensions.is(
  public.eva_clinic_session_package_request(2, 9980, 'chave-compra-00000015', 'Psicologia', pg_temp.cart(2)) ->> 'totalCents',
  '9980', 'carrinho de 2');
select extensions.is(
  (select count(*)::int from private.eva_clinic_session_slots z join private.eva_clinic_session_packages p on p.id = z.package_id
    where p.sessions = 2),
  2, 'carrinho: um horário guardado por sessão');
select extensions.throws_ok(
  format($q$select public.eva_clinic_session_slot_request(%L)$q$,
    (select z.id from private.eva_clinic_session_slots z join private.eva_clinic_session_packages p on p.id = z.package_id
      where p.sessions = 2 order by z.slot_no limit 1)),
  '42501', 'patient_session_slot_unavailable', 'antes do pagamento nenhum pedido nasce');
update public.eva_finance_installments set status = 'paid'
 where id = (select installment_id from private.eva_clinic_session_packages where sessions = 2);
select extensions.is(
  jsonb_array_length(public.eva_clinic_session_package_context() -> 'pendingSlots'),
  2, 'pago: os dois horários seguem para confirmar');

-- Pagamento parcial: nada de crédito, e o pacote não fica aberto calado.
select extensions.is(
  public.eva_clinic_session_package_request(3, 14970, 'chave-compra-00000016', 'Psicologia', pg_temp.cart(3)) ->> 'totalCents',
  '14970', 'carrinho de 3');
update public.eva_finance_installments set status = 'partial'
 where id = (select installment_id from private.eva_clinic_session_packages where sessions = 3);
update private.eva_clinic_session_packages set expires_on = (now() at time zone 'America/Sao_Paulo')::date - 1 where sessions = 3;
select private.eva_clinic_session_expire('f9100000-0000-4000-8000-000000000001');
select extensions.is(
  (select status || ':' || review_reason from private.eva_clinic_session_packages where sessions = 3),
  'REVIEW:partial_payment', 'parcial vencido: revisão');
select extensions.is(
  (select private.eva_clinic_session_balance(id) from private.eva_clinic_session_packages where sessions = 3),
  0, 'parcial: nenhum crédito');
select extensions.is(
  (public.eva_clinic_session_package_context() ->> 'paymentReview')::boolean,
  true, 'parcial: o paciente vê que está em revisão');

-- Estorno antes de a fila dar a parcela como paga: nenhum crédito nasce.
select extensions.is(
  public.eva_clinic_session_package_request(5, 24950, 'chave-compra-00000018', 'Psicologia', pg_temp.cart(5)) ->> 'totalCents',
  '24950', 'carrinho de 5');
insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event)
select 'f9100000-0000-4000-8000-000000000001', 'conta-teste', 'evento-estorno-antes',
       jsonb_build_object('eventType', 'PAYMENT_REFUNDED', 'externalReference', 'eva-contract-charge:' || installment_id::text)
  from private.eva_clinic_session_packages where sessions = 5;
select extensions.is(
  (select status from private.eva_clinic_session_packages where sessions = 5),
  'AWAITING_PAYMENT', 'estorno antes do pago: o pacote ainda espera a parcela');
update public.eva_finance_installments set status = 'paid'
 where id = (select installment_id from private.eva_clinic_session_packages where sessions = 5);
select extensions.is(
  (select status || ':' || review_reason from private.eva_clinic_session_packages where sessions = 5),
  'REVIEW:reversed_before_paid', 'estorno antes do pago: revisão, sem crédito');
select extensions.is(
  (select private.eva_clinic_session_balance(id) from private.eva_clinic_session_packages where sessions = 5),
  0, 'estorno antes do pago: extrato vazio');
select extensions.is(
  (select count(*)::int from public.eva_data_quality_issues i join private.eva_clinic_session_packages p on p.id = i.entity_id
    where p.sessions = 5 and i.issue_code = 'clinic_session_payment_reversed'),
  1, 'estorno antes do pago: pendência para a equipe');

-- ── 11. Flag desligada depois da compra ─────────────────────────────────────────────────────
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'f9100000-0000-4000-8000-000000000001' and flag_key = 'eva.clinic_session_package';
select extensions.is(
  public.eva_clinic_session_package_context() ->> 'enabled',
  'true', 'flag desligada: paciente segue vendo o que pagou');
select extensions.is(
  public.eva_clinic_session_package_context() ->> 'reason',
  'DISABLED', 'flag desligada: só a compra sai');
select extensions.throws_ok(
  $$select public.eva_clinic_session_package_request(1, 4990, 'chave-compra-00000007', 'Psicologia', pg_temp.cart(1))$$,
  '42501', 'patient_session_package_disabled', 'flag desligada bloqueia a compra');
-- Mais um crédito restaurado, que fica para o teste de vencimento.
insert into private.eva_clinic_session_ledger(empresa_id, package_id, request_id, kind, delta)
values ('f9100000-0000-4000-8000-000000000001', 'f9800000-0000-4000-8000-000000000001',
        'f9300000-0000-4000-8000-000000000009', 'RESTORE', 1);
select extensions.is(
  public.eva_clinic_session_package_refund('f9800000-0000-4000-8000-000000000001', 1, 'chave-reembolso-000004') ->> 'refundCents',
  '4990', 'flag desligada: reembolso segue valendo');

-- ── 12. Vencimento ───────────────────────────────────────────────────────────────────────────
update private.eva_clinic_session_packages set credits_expire_at = now() - interval '1 minute'
 where id = 'f9800000-0000-4000-8000-000000000001';
select extensions.is(pg_temp.available(), 0, 'crédito vencido não vale');
select private.eva_clinic_session_expire('f9100000-0000-4000-8000-000000000001');
select extensions.is(
  (select delta from private.eva_clinic_session_ledger
    where package_id = 'f9800000-0000-4000-8000-000000000001' and kind = 'EXPIRE'),
  -1, 'crédito vencido sai do extrato');

select * from extensions.finish();
rollback;
