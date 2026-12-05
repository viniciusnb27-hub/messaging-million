-- 20261109110000 (trem vender, frente cobranca, 2.4-D): evento do Asaas sem correlação vira HELD com
-- motivo e entra no alerta de cobrança travada. Caso real sintetizado: pagamento de R$ 45 sem
-- external_reference, parado em PENDING_PROCESSING. Fixtures sintéticas, desfeitas no rollback.
-- Cobre: flag desligada (nada muda), os dois motivos, carência de 1 hora, isolamento por empresa e
-- conta, evento OBSERVE sem alerta, órfão em espera, permanência como divergência e liberação
-- quando a correlação chega depois.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();
select set_config('request.jwt.claim.role', 'service_role', true);
select set_config('eva.asaas_inbox_scope', '', true);

-- ── Catálogo ──
select extensions.ok((select not enabled from private.eva_feature_flag_defaults
  where flag_key = 'eva.asaas_evento_sem_correlacao'), 'the flag is born off');
select extensions.ok((select bool_and(not has_function_privilege(r.rolname,
    'private.eva_finance_asaas_inbox_uncorrelated_hold(uuid,uuid,text,integer)', 'EXECUTE'))
  from (values ('anon'), ('authenticated'), ('service_role')) r(rolname)), 'no API role executes the hold helper');
select extensions.ok(has_function_privilege('service_role',
    'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated',
    'public.eva_finance_asaas_payment_inbox_process_scoped(uuid,uuid,text,integer)', 'EXECUTE'),
  'the scoped selector keeps its grant');

-- ── Fixtures ──
insert into auth.users(id, email) values ('f4d00000-0000-4000-8000-000000000001', 'f4d-sem-correlacao@example.invalid');
insert into public.profiles(id, active) values ('f4d00000-0000-4000-8000-000000000001', true)
  on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'Synthetic allowed scope', 'synthetic-allowed-scope', true),
  ('f4d10000-0000-4000-8000-00000000000b', 'F4D outra empresa', 'f4d-outra', true)
  on conflict (id) do nothing;
insert into public.eva_products(id, code, name, status, sales_enabled, billing_enabled) values
  ('60b8234a-cc43-4976-81ed-2919b3fde541', 'SCOPED_MOBI_FIXTURE', 'Synthetic MobiMedical', 'active', true, true)
  on conflict (id) do nothing;
insert into public.pipelines(id, name, owner_id, empresa_id)
  values ('f4d30000-0000-4000-8000-000000000001', 'F4D', 'f4d00000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.pipeline_stages(id, pipeline_id, name, empresa_id)
  values ('f4d30000-0000-4000-8000-000000000002', 'f4d30000-0000-4000-8000-000000000001', 'F4D', '8669ed16-61bf-41e1-a95a-35d27ea2972e');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name)
  values ('f4d30000-0000-4000-8000-000000000003', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4d30000-0000-4000-8000-000000000001',
    'f4d30000-0000-4000-8000-000000000002', 'Paciente sintético');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, source_lead_id, legacy_source, legacy_id)
  values ('f4d30000-0000-4000-8000-000000000004', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'person', 'Paciente sintético',
    'f4d30000-0000-4000-8000-000000000003', 'f4d-test', 'cu1');
insert into public.eva_finance_settings(empresa_id, gateway_provider, gateway_mode, tax_rate_bps)
  values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'asaas', 'live', 0)
  on conflict (empresa_id) do update set gateway_provider = 'asaas', gateway_mode = 'live', tax_rate_bps = 0;

create function pg_temp.scope() returns jsonb language sql as $$
  select public.eva_finance_asaas_payment_inbox_process_scoped('8669ed16-61bf-41e1-a95a-35d27ea2972e',
    '60b8234a-cc43-4976-81ed-2919b3fde541', 'scope-account', 25)
$$;
create function pg_temp.ev(p_id text, p_type text, p_category text, p_sub text default null,
  p_age interval default interval '2 hours', p_empresa uuid default '8669ed16-61bf-41e1-a95a-35d27ea2972e',
  p_account text default 'scope-account')
returns uuid language sql as $$
  insert into private.eva_finance_asaas_event_inbox(empresa_id, account_ref, event_id, normalized_event, received_at)
  values (p_empresa, p_account, p_id, jsonb_build_object('eventId', p_id, 'eventType', p_type, 'paymentId', 'pay_' || p_id,
    'paymentStatus', 'RECEIVED', 'category', p_category, 'grossAmountCents', 4500, 'netAmountCents', 4500,
    'customerId', 'cus_f4d') || case when p_sub is null then '{}'::jsonb else jsonb_build_object('subscriptionId', p_sub) end,
    now() - p_age)
  returning id
$$;
create function pg_temp.st(p_id text) returns text language sql as $$
  select status || '/' || coalesce(hold_reason, '-') from private.eva_finance_asaas_event_inbox where event_id = p_id
$$;
create function pg_temp.alerts(p_id text) returns integer language sql as $$
  select count(*)::integer from public.eva_data_quality_issues q
    join private.eva_finance_asaas_event_inbox i on i.id = q.entity_id
   where i.event_id = p_id and q.issue_code = 'cobranca_travada' and q.status = 'OPEN'
$$;

select pg_temp.ev('evt_f4d_45', 'PAYMENT_RECEIVED', 'RECEIVED');
select pg_temp.ev('evt_f4d_sub', 'PAYMENT_RECEIVED', 'RECEIVED', 'sub_f4d_desconhecida');
select pg_temp.ev('evt_f4d_new', 'PAYMENT_RECEIVED', 'RECEIVED', null, interval '5 minutes');
select pg_temp.ev('evt_f4d_obs', 'PAYMENT_CREATED', 'OBSERVE');
select pg_temp.ev('evt_f4d_emp', 'PAYMENT_RECEIVED', 'RECEIVED', null, interval '2 hours', 'f4d10000-0000-4000-8000-00000000000b');
select pg_temp.ev('evt_f4d_acc', 'PAYMENT_RECEIVED', 'RECEIVED', null, interval '2 hours',
  '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'other-account');
insert into private.eva_finance_asaas_inbox_waits(inbox_id, empresa_id, account_ref, attempts, last_reason, next_attempt_at)
select pg_temp.ev('evt_f4d_wait', 'PAYMENT_RECEIVED', 'RECEIVED', 'sub_f4d_espera'),
  '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'scope-account', 1, 'sale_not_found', now() + interval '1 hour';

-- ── 1. Flag desligada: nada muda ──
create temporary table f4d_off on commit drop as select pg_temp.scope() as r;
grant all on f4d_off to public;
select extensions.ok((select not (r ? 'uncorrelated') and not (r ? 'stuckAlerts') from f4d_off),
  'flag off: the receipt has no new key');
select extensions.is(pg_temp.st('evt_f4d_45'), 'PENDING_PROCESSING/-', 'flag off: the event stays pending, as before');
select extensions.is(pg_temp.alerts('evt_f4d_45'), 0, 'flag off: no alert');

-- ── 2. Flag ligada ──
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.asaas_evento_sem_correlacao', true);
create temporary table f4d_on on commit drop as select pg_temp.scope() as r;
grant all on f4d_on to public;
select extensions.is(pg_temp.st('evt_f4d_45'), 'HELD/asaas_event_uncorrelated',
  'the R$ 45 shape, without reference or subscription, is held with its own reason');
select extensions.is(pg_temp.st('evt_f4d_sub'), 'HELD/canonical_subscription_missing',
  'an unknown subscription keeps the reason the orphan adoption reads');
select extensions.is(pg_temp.st('evt_f4d_new'), 'PENDING_PROCESSING/-', 'an event younger than 1 hour keeps waiting for the checkout');
select extensions.is(pg_temp.st('evt_f4d_emp'), 'PENDING_PROCESSING/-', 'another company is untouched');
select extensions.is(pg_temp.st('evt_f4d_acc'), 'PENDING_PROCESSING/-', 'another account of the same company is untouched');
select extensions.is(pg_temp.st('evt_f4d_wait'), 'PENDING_PROCESSING/-', 'an orphan still waiting stays with the adoption flow');
select extensions.is(pg_temp.st('evt_f4d_obs'), 'HELD/asaas_event_uncorrelated', 'a notice without money also leaves the queue');
select extensions.is(pg_temp.alerts('evt_f4d_45'), 1, 'the money event raises the stuck charge alert');
select extensions.is(pg_temp.alerts('evt_f4d_sub'), 1, 'the unknown subscription raises the alert too');
select extensions.is(pg_temp.alerts('evt_f4d_obs'), 0, 'a notice without money raises no alert');
select extensions.is((select (r->>'stuckAlerts')::integer from f4d_on), 2,
  'the alerts run with this flag alone, without eva.asaas_eventos_informativos');
select extensions.is((select (r#>>'{uncorrelated,held}')::integer from f4d_on), 3, 'the receipt counts the held events');
select extensions.ok(not exists(select 1 from public.eva_finance_payments where provider_payment_id = 'pay_evt_f4d_45'),
  'nothing is posted: holding never writes money');

-- ── 3. Idempotente ──
create temporary table f4d_again on commit drop as select pg_temp.scope() as r;
grant all on f4d_again to public;
select extensions.ok((select (r#>>'{uncorrelated,held}')::integer = 0 and (r->>'stuckAlerts')::integer = 0 from f4d_again)
  and pg_temp.alerts('evt_f4d_45') = 1, 'a second cycle holds nothing and does not repeat the alert');

-- ── 4. A correlação chega depois: volta para a fila e o alerta fecha ──
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, contract_number, status,
  gross_amount_cents, legacy_source, legacy_id)
values ('f4d40000-0000-4000-8000-000000000001', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4d30000-0000-4000-8000-000000000004',
  'f4d30000-0000-4000-8000-000000000003', 'F4D-1', 'active', 4500, 'f4d-test', 'k1');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
  external_charge_id, legacy_source, legacy_id)
values ('f4d40000-0000-4000-8000-000000000002', '8669ed16-61bf-41e1-a95a-35d27ea2972e', 'f4d40000-0000-4000-8000-000000000001',
  1, public.eva_today(), 4500, 'pending', 'pay_evt_f4d_45', 'f4d-test', 'i1');
insert into public.eva_commands(id, empresa_id, product_id, command_type, aggregate_type, aggregate_id, idempotency_key,
  payload, status, required_capability, risk_class, external_effect, reason_code, actor_user_id)
values ('f4d40000-0000-4000-8000-000000000003', '8669ed16-61bf-41e1-a95a-35d27ea2972e', '60b8234a-cc43-4976-81ed-2919b3fde541',
  'patient.plan.subscription.transition', 'finance.contract', 'f4d40000-0000-4000-8000-000000000001', 'f4d-command-1', '{}',
  'EXECUTED', 'patient.plan.self', 'HIGH', false, 'FINANCE_CONTROL', 'f4d00000-0000-4000-8000-000000000001');
insert into private.eva_finance_asaas_payment_correlations(empresa_id, account_ref, provider_payment_id, external_reference,
  installment_id, product_id, beneficiary_client_id, entitlement_type, remaining_uses, valid_until, source_contract_id,
  expected_amount_cents, command_id)
values ('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'scope-account', 'pay_evt_f4d_45', 'f4d-ref',
  'f4d40000-0000-4000-8000-000000000002', '60b8234a-cc43-4976-81ed-2919b3fde541', 'f4d30000-0000-4000-8000-000000000003',
  'PA', null, now() + interval '1 month', 'f4d40000-0000-4000-8000-000000000001', 4500, 'f4d40000-0000-4000-8000-000000000003');
select extensions.is((private.eva_finance_asaas_inbox_uncorrelated_hold('8669ed16-61bf-41e1-a95a-35d27ea2972e',
    '60b8234a-cc43-4976-81ed-2919b3fde541', 'scope-account', 100)->>'released')::integer, 1,
  'the event with a late correlation is released');
select extensions.is(pg_temp.st('evt_f4d_45'), 'PENDING_PROCESSING/-', 'it is back in the queue for the canonical worker');
select extensions.is(pg_temp.alerts('evt_f4d_45'), 0, 'its alert is closed');
select extensions.is(pg_temp.st('evt_f4d_obs'), 'HELD/asaas_event_uncorrelated', 'an event still without correlation stays held');

select * from extensions.finish();
rollback;
