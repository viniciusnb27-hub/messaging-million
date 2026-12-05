-- 20261026410000_eva_nfse_brasilnfe: NFS-e automática (flag, fila idempotente, só PAGANTE,
-- cancelamento por estorno, RLS por empresa, acesso, DRE sem duplicar).
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, token ou nota real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.today_sp(p_days integer) returns date language sql as $$
  select (now() at time zone 'America/Sao_Paulo')::date + p_days
$$;

insert into auth.users(id, email) values
  ('f7000000-0000-4000-8000-0000000000c1', 'nfse-dono@example.invalid'),
  ('f7000000-0000-4000-8000-000000000002', 'nfse-vendedor@example.invalid');
insert into public.profiles(id, name, active) values
  ('f7000000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('f7000000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('f7000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('f7000000-0000-4000-8000-000000000002', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'f7000000-0000-4000-8000-0000000000c1', 'Synthetic nfse owner');

insert into public.crm_empresas(id, name, slug, active) values
  ('f7100000-0000-4000-8000-000000000001', 'NFS-e fixture', 'nfse-fixture', true),
  ('f7100000-0000-4000-8000-000000000002', 'NFS-e outra empresa', 'nfse-outra', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f7100000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-0000000000c1', 'operator', true),
  ('f7100000-0000-4000-8000-000000000001', 'f7000000-0000-4000-8000-000000000002', 'seller', true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('f7700000-0000-4000-8000-000000000001', 'Funil', 'f7000000-0000-4000-8000-0000000000c1', 0,
   'f7100000-0000-4000-8000-000000000001');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('f7710000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'Novo', 0, '#64748b',
   'f7100000-0000-4000-8000-000000000001');

-- Seis clientes: pagante, cortesia, dependente, degustação, pagante com valor zero e pagante antigo.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('f7600000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'f7710000-0000-4000-8000-000000000001', 'Pagante', '5541988887001'),
  ('f7600000-0000-4000-8000-000000000002', 'f7100000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'f7710000-0000-4000-8000-000000000001', 'Cortesia', '5541988887002'),
  ('f7600000-0000-4000-8000-000000000003', 'f7100000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'f7710000-0000-4000-8000-000000000001', 'Dependente', '5541988887003'),
  ('f7600000-0000-4000-8000-000000000004', 'f7100000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'f7710000-0000-4000-8000-000000000001', 'Degustacao', '5541988887004'),
  ('f7600000-0000-4000-8000-000000000005', 'f7100000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'f7710000-0000-4000-8000-000000000001', 'Pagante zero', '5541988887005'),
  ('f7600000-0000-4000-8000-000000000006', 'f7100000-0000-4000-8000-000000000001', 'f7700000-0000-4000-8000-000000000001', 'f7710000-0000-4000-8000-000000000001', 'Pagante antigo', '5541988887006');

insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, document, source_lead_id, legacy_source, legacy_id) values
  ('f7400000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', 'person', 'Ana Pagante', '52998224725', 'f7600000-0000-4000-8000-000000000001', 'nfse-test', 'c1'),
  ('f7400000-0000-4000-8000-000000000002', 'f7100000-0000-4000-8000-000000000001', 'person', 'Bruno Cortesia', '11144477735', 'f7600000-0000-4000-8000-000000000002', 'nfse-test', 'c2'),
  ('f7400000-0000-4000-8000-000000000003', 'f7100000-0000-4000-8000-000000000001', 'person', 'Carla Dependente', '39053344705', 'f7600000-0000-4000-8000-000000000003', 'nfse-test', 'c3'),
  ('f7400000-0000-4000-8000-000000000004', 'f7100000-0000-4000-8000-000000000001', 'person', 'Davi Degustacao', '12345678909', 'f7600000-0000-4000-8000-000000000004', 'nfse-test', 'c4'),
  ('f7400000-0000-4000-8000-000000000005', 'f7100000-0000-4000-8000-000000000001', 'person', 'Eva Zero', '71428793860', 'f7600000-0000-4000-8000-000000000005', 'nfse-test', 'c5'),
  ('f7400000-0000-4000-8000-000000000006', 'f7100000-0000-4000-8000-000000000001', 'person', 'Fabio Antigo', '98765432100', 'f7600000-0000-4000-8000-000000000006', 'nfse-test', 'c6');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status, gross_amount_cents, legacy_source, legacy_id)
select ('f7500000-0000-4000-8000-00000000000' || n)::uuid, 'f7100000-0000-4000-8000-000000000001',
       ('f7400000-0000-4000-8000-00000000000' || n)::uuid, ('f7600000-0000-4000-8000-00000000000' || n)::uuid,
       'NFSE-' || n, 'active', 3990, 'nfse-test', 'k' || n
  from generate_series(1, 6) n;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status, legacy_source, legacy_id)
select ('f7800000-0000-4000-8000-00000000000' || n)::uuid, 'f7100000-0000-4000-8000-000000000001',
       ('f7500000-0000-4000-8000-00000000000' || n)::uuid, 1, pg_temp.today_sp(0),
       case when n = 5 then 0 else 3990 end, 'paid', 'nfse-test', 'i' || n
  from generate_series(1, 6) n;
-- Seis pagamentos confirmados do Asaas; o 6º é de dez dias atrás (antes da data de início).
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select ('f7900000-0000-4000-8000-00000000000' || n)::uuid, 'f7100000-0000-4000-8000-000000000001',
       ('f7800000-0000-4000-8000-00000000000' || n)::uuid, 'asaas', 'nfse-pay-' || n, 'confirmed',
       case when n = 5 then 0 else 3990 end,
       case when n = 6 then now() - interval '10 days' else now() - interval '1 hour' end
  from generate_series(1, 6) n;

-- O status do cliente vem da regra do banco (eva_client_status_resolve). Aqui ela é trocada, só
-- dentro desta transação, por uma tabela de teste para fixar o status de cada cliente.
create table public.zz_nfse_status(lead_id uuid primary key, status text);
insert into public.zz_nfse_status(lead_id, status) values
  ('f7600000-0000-4000-8000-000000000001', 'PAGANTE'),
  ('f7600000-0000-4000-8000-000000000002', 'CORTESIA'),
  ('f7600000-0000-4000-8000-000000000003', 'DEPENDENTE'),
  ('f7600000-0000-4000-8000-000000000004', 'DEGUSTACAO'),
  ('f7600000-0000-4000-8000-000000000005', 'PAGANTE'),
  ('f7600000-0000-4000-8000-000000000006', 'PAGANTE');
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable as $$
  select jsonb_build_object('status', (select z.status from public.zz_nfse_status z where z.lead_id = p_client_id))
$$;

-- Configuração fiscal completa.
insert into public.eva_nfse_settings(empresa_id, cnpj_prestador, inscricao_municipal, item_lista_servico, codigo_cnae,
  municipio_prestacao_ibge, aliquota_iss_bps, regime_tributario, emit_from)
values ('f7100000-0000-4000-8000-000000000001', '12345678000195', '12345', '040101', '8630504',
  '4106902', 300, 'SIMPLES_NACIONAL', pg_temp.today_sp(-2));

-- ── 1. Estrutura e acesso ────────────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.nfse_emission'),
  false, 'a flag eva.nfse_emission nasce desligada');
select extensions.ok(
  (select bool_and(relrowsecurity) from pg_class
    where oid in ('public.eva_nfse_settings'::regclass, 'public.eva_nfse_invoices'::regclass, 'public.eva_nfse_files'::regclass)),
  'RLS ligada nas três tabelas');
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_nfse_sweep(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_nfse_sweep(integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_nfse_claim(integer,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_nfse_report(uuid,text,jsonb)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_nfse_claim(integer,text)', 'EXECUTE'),
  'só o service_role executa a varredura, o claim e o relatório');
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_nfse_overview(uuid,text,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_nfse_retry(uuid,uuid)', 'EXECUTE'),
  'anon não chega às telas');

-- ── 2. Flag desligada: nada entra na fila ────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((public.eva_nfse_sweep(50) ->> 'enqueued')::int, 0, 'flag desligada: nenhuma nota enfileirada');
select extensions.is(jsonb_array_length(public.eva_nfse_claim(10)), 0, 'flag desligada: o claim não devolve nada');
reset role;
select extensions.is((select count(*)::int from public.eva_nfse_invoices), 0, 'flag desligada: tabela vazia');

-- ── 3. Flag ligada: só PAGANTE, valor maior que zero, depois da data de início ───────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f7100000-0000-4000-8000-000000000001', 'eva.nfse_emission', true);
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((public.eva_nfse_sweep(50) ->> 'enqueued')::int, 1, 'enfileira só o pagamento do PAGANTE');
reset role;
select extensions.is(
  (select count(*)::int from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000001'),
  1, 'o pagamento do PAGANTE tem uma nota');
select extensions.is(
  (select count(*)::int from public.eva_nfse_invoices
    where payment_id in ('f7900000-0000-4000-8000-000000000002', 'f7900000-0000-4000-8000-000000000003',
                         'f7900000-0000-4000-8000-000000000004')),
  0, 'nunca CORTESIA, DEPENDENTE nem DEGUSTACAO');
select extensions.is(
  (select count(*)::int from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000005'),
  0, 'nunca valor zero');
select extensions.is(
  (select count(*)::int from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000006'),
  0, 'pagamento anterior à data de início não gera nota');
select extensions.is(
  (select tomador_doc_masked from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000001'),
  '***.982.247-**', 'o documento do tomador fica só mascarado');
select extensions.is(
  (select count(*)::int from public.eva_nfse_invoices i where to_jsonb(i)::text like '%52998224725%'),
  0, 'o CPF completo não está na fila');

-- Idempotente: varrer de novo não cria outra nota para o mesmo pagamento.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((public.eva_nfse_sweep(50) ->> 'enqueued')::int, 0, 'segunda varredura não duplica');
reset role;
select extensions.is((select count(*)::int from public.eva_nfse_invoices), 1, 'uma nota por pagamento');

-- Uma segunda nota para o mesmo pagamento é recusada pelo banco.
select extensions.throws_ok(
  $$insert into public.eva_nfse_invoices(empresa_id, payment_id, ambiente, amount_cents, competence_date)
    values ('f7100000-0000-4000-8000-000000000001', 'f7900000-0000-4000-8000-000000000001', 'HOMOLOGACAO', 3990, current_date)$$,
  '23505', null, 'unique(payment_id): nunca duas notas para o mesmo pagamento');

-- ── 4. Claim e emissão ───────────────────────────────────────────────────────────────────
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
create temp table nfse_job on commit drop as select public.eva_nfse_claim(10) as jobs;
reset role;
select extensions.is(jsonb_array_length((select jobs from nfse_job)), 1, 'o claim devolve a nota devida');
select extensions.is((select jobs -> 0 ->> 'operation' from nfse_job), 'EMITIR', 'operação inicial é emitir');
select extensions.is((select jobs -> 0 -> 'tomador' ->> 'document' from nfse_job), '52998224725',
  'o documento completo vai só no claim, direto ao worker');
select extensions.is((select jobs -> 0 -> 'service' ->> 'itemListaServico' from nfse_job), '040101',
  'a configuração fiscal da empresa vai no claim');
select extensions.is((select attempts from public.eva_nfse_invoices limit 1), 1, 'o claim conta a tentativa');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(jsonb_array_length(public.eva_nfse_claim(10)), 0, 'enquanto a nota está reservada, ninguém mais a pega');

-- Link com a provisão de imposto do DRE: lê, não lança nada novo.
reset role;
insert into public.eva_finance_receivables(id, empresa_id, payment_id, source_contract_id, gross_amount_cents, tax_amount_cents, provider_fee_amount_cents, net_amount_cents, status, available_at)
values ('f7a00000-0000-4000-8000-000000000001', 'f7100000-0000-4000-8000-000000000001', 'f7900000-0000-4000-8000-000000000001',
        'f7500000-0000-4000-8000-000000000001', 3990, 0, 0, 3990, 'available', now());
insert into private.eva_finance_management_entries(empresa_id, event_key, line_key, entry_date, competence_month, account_code, direction, amount_cents, source_entity_type)
values ('f7100000-0000-4000-8000-000000000001', 'receivable:f7a00000-0000-4000-8000-000000000001', 'tax_provision',
        pg_temp.today_sp(0), date_trunc('month', pg_temp.today_sp(0))::date, '2.01', 'debit', 618, 'eva_finance_receivable')
on conflict (empresa_id, event_key, line_key) do nothing;
create temp table nfse_entries_before on commit drop as
  select count(*)::int as n from private.eva_finance_management_entries where empresa_id = 'f7100000-0000-4000-8000-000000000001';

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_nfse_report(
  (select id from public.eva_nfse_invoices limit 1), 'ISSUED',
  jsonb_build_object('invoiceNumber', '1000', 'verificationCode', 'ABCD-1234', 'issCents', 120,
                     'pdfBase64', 'UERGLWZha2U=', 'xmlBase64', 'WE1MLWZha2U='));
reset role;
select extensions.is((select status from public.eva_nfse_invoices limit 1), 'EMITIDA', 'nota emitida');
select extensions.is((select invoice_number from public.eva_nfse_invoices limit 1), '1000', 'guarda o número da nota');
select extensions.is((select provision_cents from public.eva_nfse_invoices limit 1), 618::bigint,
  'a nota se liga à provisão de imposto já lançada no DRE');
select extensions.is(
  (select count(*)::int from private.eva_finance_management_entries where empresa_id = 'f7100000-0000-4000-8000-000000000001'),
  (select n from nfse_entries_before), 'a nota não lança nada novo no razão gerencial: sem duplicar');
select extensions.is((select count(*)::int from public.eva_nfse_files), 2, 'PDF e XML guardados');
select extensions.is(
  (select count(*)::int from public.eva_event_ledger where event_type = 'finance.nfse.issued'), 1,
  'a emissão vira evento no registro');

-- ── 5. Estorno do pagamento cancela a nota ───────────────────────────────────────────────
update public.eva_finance_payments set status = 'refunded', reversed_at = now(), reversal_reason = 'teste'
 where id = 'f7900000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((public.eva_nfse_sweep(50) ->> 'cancelRequested')::int, 1, 'estorno pede o cancelamento da nota');
create temp table nfse_cancel_job on commit drop as select public.eva_nfse_claim(10) as jobs;
select extensions.is((select jobs -> 0 ->> 'operation' from nfse_cancel_job), 'CANCELAR', 'a operação é cancelar');
select extensions.is((select jobs -> 0 ->> 'invoiceNumber' from nfse_cancel_job), '1000', 'cancela o número emitido');
select public.eva_nfse_report((select id from public.eva_nfse_invoices limit 1), 'CANCELLED', '{}'::jsonb);
reset role;
select extensions.is((select status from public.eva_nfse_invoices limit 1), 'CANCELADA', 'nota cancelada');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((public.eva_nfse_sweep(50) ->> 'enqueued')::int, 0, 'pagamento estornado não gera nota nova');
reset role;

-- Pagamento estornado antes de emitir: a nota nunca emitida vira CANCELADA sem falar com o provedor.
update public.eva_finance_payments set status = 'confirmed', reversed_at = null, reversal_reason = null
 where id = 'f7900000-0000-4000-8000-000000000001';
insert into public.eva_nfse_invoices(empresa_id, payment_id, ambiente, amount_cents, competence_date, status)
values ('f7100000-0000-4000-8000-000000000001', 'f7900000-0000-4000-8000-000000000002', 'HOMOLOGACAO', 3990, current_date, 'PENDENTE');
update public.eva_finance_payments set status = 'chargeback', reversed_at = now(), reversal_reason = 'teste' where id = 'f7900000-0000-4000-8000-000000000002';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is((public.eva_nfse_sweep(50) ->> 'cancelledDirect')::int, 1, 'nota pendente de pagamento estornado é cancelada direto');
reset role;
select extensions.is(
  (select status from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000002'),
  'CANCELADA', 'status CANCELADA');

-- ── 6. Erro seguro e reemissão ───────────────────────────────────────────────────────────
update public.eva_nfse_invoices set status = 'PENDENTE', phase = 'EMITIR', attempts = 1, claimed_at = now(),
  cancelled_at = null, reason_code = null, reason_message = null, cancel_requested_at = null
 where payment_id = 'f7900000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_nfse_report(
  (select id from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000001'), 'FAILED',
  jsonb_build_object('reasonCode', 'dados_invalidos', 'reasonMessage', 'Tomador 52998224725 recusado pela prefeitura'));
reset role;
select extensions.is(
  (select status from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000001'),
  'ERRO', 'recusa do provedor vira ERRO');
select extensions.is(
  (select reason_message from public.eva_nfse_invoices where payment_id = 'f7900000-0000-4000-8000-000000000001'),
  'Tomador *** recusado pela prefeitura', 'o motivo guardado não leva CPF');
select extensions.throws_ok(
  $$update public.eva_nfse_invoices set reason_message = 'CPF 52998224725' where status = 'ERRO'$$,
  '23514', null, 'o banco recusa motivo com sequência longa de dígitos');

-- ── 7. Telas: RLS por empresa e capacidade ───────────────────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f7000000-0000-4000-8000-000000000002"}', true);
select extensions.is((select count(*)::int from public.eva_nfse_invoices), 0, 'vendedor (sem financeiro) não vê notas');
select extensions.throws_ok(
  $$select public.eva_nfse_overview('f7100000-0000-4000-8000-000000000001')$$,
  '42501', null, 'vendedor não abre a visão geral');
select extensions.throws_ok(
  $$select public.eva_nfse_overview('f7100000-0000-4000-8000-000000000002')$$,
  '42501', null, 'e muito menos a de outra empresa');
select extensions.throws_ok(
  $$select public.eva_nfse_retry('f7100000-0000-4000-8000-000000000001',
      (select id from public.eva_nfse_invoices limit 1))$$,
  '42501', null, 'vendedor não reemite');
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f7000000-0000-4000-8000-0000000000c1"}', true);
select extensions.ok(
  (public.eva_nfse_overview('f7100000-0000-4000-8000-000000000001') ->> 'flagEnabled')::boolean,
  'a Diretoria vê a flag ligada');
select extensions.is(
  (public.eva_nfse_overview('f7100000-0000-4000-8000-000000000001') -> 'summary' ->> 'erro')::int, 1,
  'a visão geral conta a nota com erro');
select extensions.is(
  (select count(*)::int from public.eva_nfse_invoices where empresa_id = 'f7100000-0000-4000-8000-000000000002'),
  0, 'nenhuma nota vaza para a empresa sem notas');
select extensions.is(
  (public.eva_nfse_retry('f7100000-0000-4000-8000-000000000001',
     (select id from public.eva_nfse_invoices where status = 'ERRO' limit 1)) ->> 'status'),
  'PENDENTE', 'reemitir devolve a nota para a fila');
select extensions.is(
  (public.eva_nfse_settings_save('f7100000-0000-4000-8000-000000000001',
     '{"cnpjPrestador":"12.345.678/0001-95","inscricaoMunicipal":"999","itemListaServico":"040101","codigoCnae":"8630-5/04","municipioPrestacaoIbge":"4106902","aliquotaIssBps":350,"regimeTributario":"SIMPLES_NACIONAL","ambiente":"HOMOLOGACAO","emitFrom":"2026-11-01"}'::jsonb)
     ->> 'aliquota_iss_bps')::int, 350, 'a Diretoria salva a configuração fiscal');
select extensions.throws_ok(
  $$select public.eva_nfse_settings_save('f7100000-0000-4000-8000-000000000001', '{"cnpjPrestador":"123"}'::jsonb)$$,
  '23514', null, 'CNPJ inválido é recusado pelo banco');
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"f7000000-0000-4000-8000-000000000002"}', true);
select extensions.throws_ok(
  $$select public.eva_nfse_settings_save('f7100000-0000-4000-8000-000000000001', '{"inscricaoMunicipal":"1"}'::jsonb)$$,
  '42501', null, 'vendedor não altera a configuração fiscal');
reset role;

select * from extensions.finish();
rollback;
