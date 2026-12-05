-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/124_rotinas_carencia_limpeza.test.sql
-- J2: duas rotinas que faltaram (migration 202610200410).
--
-- Prova que:
--   * END_WAITING_PERIODS continua tirando da carência beneficiário e
--     assinatura, e agora abre a conferência das vidas da telemedicina
--     (telemedicine_life_jobs) de quem saiu da carência, sem duplicar, e de
--     quem já tinha saído e ficou sem vida e sem conferência;
--   * carência ainda correndo, plano funerário, assinatura cancelada e vida
--     já ativa na EVA não abrem conferência; outra empresa não é tocada;
--   * a rotina nova EXPIRE_STAGED_PORTFOLIO_IMPORTS marca como EXPIRED o lote
--     da carteira preparado e parado há mais de N dias (padrão 7,
--     configurável na rotina), apaga só os dados de preparo das famílias não
--     gravadas, deixa intacto o que já foi gravado, os lotes aprovados, os
--     recentes e os de outra empresa, e registra na auditoria;
--   * lista inteira de tipos de rotina e lista padrão de rotinas de planos
--     com o tipo novo; a empresa de veículos (como o Celomar) não ganha nada.
--
-- Dados fictícios. Roda como postgres.
begin;
set local timezone to 'UTC';
select plan(69);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------
select is(
  (select count(*)::integer from pg_proc p
   where p.oid in (
       'gestor_private.end_waiting_periods(uuid,date)'::regprocedure,
       'gestor_private.expire_stale_luto_portfolio_imports(uuid,integer,timestamptz)'::regprocedure,
       'gestor_private.run_safe_job_handler(uuid)'::regprocedure)
     and p.prosecdef
     and 'search_path=""' = any(p.proconfig)),
  3,
  'rotinas rodam como SECURITY DEFINER com search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor_private.end_waiting_periods(uuid,date)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.end_waiting_periods(uuid,date)', 'execute')
  and not has_function_privilege('anon', 'gestor_private.expire_stale_luto_portfolio_imports(uuid,integer,timestamptz)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.expire_stale_luto_portfolio_imports(uuid,integer,timestamptz)', 'execute')
  and has_function_privilege('service_role', 'gestor_private.end_waiting_periods(uuid,date)', 'execute')
  and has_function_privilege('service_role', 'gestor_private.expire_stale_luto_portfolio_imports(uuid,integer,timestamptz)', 'execute'),
  'só o servidor executa as rotinas'
);
select is(
  (select count(*)::integer
   from unnest(array[
     'GENERATE_INVOICES', 'CREATE_EXTERNAL_CHARGES', 'MARK_OVERDUE', 'EMIT_DELINQUENCY_EVENTS',
     'SUSPEND_BENEFITS', 'END_WAITING_PERIODS', 'MAKE_COMMISSIONS_ELIGIBLE', 'RECONCILE_MANUAL',
     'DELIVER_EVA_OUTBOX', 'RETRY_INTEGRATIONS', 'MONITOR_DEAD_LETTERS', 'CHECK_PROVIDER_HEALTH',
     'PURGE_TEMPORARY_FILES', 'GENERATE_ASSET_RECEIVABLES', 'MARK_ASSET_RECEIVABLES_OVERDUE',
     'EXPIRE_PUBLIC_PAYMENT_SESSIONS', 'RUN_COLLECTION_CADENCE', 'EXPIRE_VEHICLE_RESERVATIONS',
     'ISSUE_PLAN_GATEWAY_CHARGES', 'EXPIRE_STAGED_PORTFOLIO_IMPORTS']) t
   where position(quote_literal(t) in (
     select pg_get_constraintdef(oid) from pg_constraint where conname = 'scheduled_jobs_job_type_check')) > 0),
  20,
  'lista inteira de tipos de rotina, com o tipo novo'
);
select is((select count(*)::integer from gestor_private.default_scheduled_jobs()), 13, 'lista padrão inteira (12 de antes + a nova)');
select is(
  (select schedule_expression || ':' || (configuration->>'staleDays')
   from gestor_private.default_scheduled_jobs() where job_type = 'EXPIRE_STAGED_PORTFOLIO_IMPORTS'),
  '30 3 * * *:7',
  'rotina nova às 03:30 com o padrão de 7 dias'
);
select ok(
  (select pg_get_constraintdef(c.oid) like '%EXPIRED%'
   from pg_constraint c
   where c.conrelid = 'gestor.luto_portfolio_imports'::regclass and c.conname = 'luto_portfolio_imports_status_check'),
  'lote aceita a situação EXPIRED'
);
select is(gestor_private.luto_import_stale_days('30'), 30, 'dias configurados valem');
select is(gestor_private.luto_import_stale_days(null), 7, 'sem configuração: 7 dias');
select is(gestor_private.luto_import_stale_days('0') + gestor_private.luto_import_stale_days('400') + gestor_private.luto_import_stale_days('abc'), 21,
  'configuração fora de 1..365 ou inválida: 7 dias');

-- ---------------------------------------------------------------------------
-- Dados fictícios (como postgres, sem RLS)
-- ---------------------------------------------------------------------------
-- A: planos com telemedicina (como a Luto). B: outra empresa de planos.
-- C: só veículos (como o Celomar).
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('00000000-0000-4000-8124-0000000000a1', 'Plano Rotinas A Ltda', 'Rotinas A', 'pgtap-j2-a', 'America/Sao_Paulo'),
  ('00000000-0000-4000-8124-0000000000a2', 'Plano Rotinas B Ltda', 'Rotinas B', 'pgtap-j2-b', 'America/Sao_Paulo'),
  ('00000000-0000-4000-8124-0000000000a3', 'Revenda Rotinas C Ltda', 'Rotinas C', 'pgtap-j2-c', 'America/Sao_Paulo');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('00000000-0000-4000-8124-0000000000f1', '00000000-0000-4000-8124-0000000000a1', 'pgtap-j2-a', 'ACTIVE'),
  ('00000000-0000-4000-8124-0000000000f2', '00000000-0000-4000-8124-0000000000a2', 'pgtap-j2-b', 'ACTIVE'),
  ('00000000-0000-4000-8124-0000000000f3', '00000000-0000-4000-8124-0000000000a3', 'pgtap-j2-c', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('00000000-0000-4000-8124-0000000000f1', '00000000-0000-4000-8124-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8124-0000000000f1', '00000000-0000-4000-8124-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('00000000-0000-4000-8124-0000000000f2', '00000000-0000-4000-8124-0000000000a2', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8124-0000000000f2', '00000000-0000-4000-8124-0000000000a2', 'telemedicine', 'OVERRIDE'),
  ('00000000-0000-4000-8124-0000000000f3', '00000000-0000-4000-8124-0000000000a3', 'vehicle_sales', 'OVERRIDE');

create function pg_temp.a() returns uuid language sql as $$ select '00000000-0000-4000-8124-0000000000a1'::uuid $$;
create function pg_temp.b() returns uuid language sql as $$ select '00000000-0000-4000-8124-0000000000a2'::uuid $$;
create function pg_temp.c() returns uuid language sql as $$ select '00000000-0000-4000-8124-0000000000a3'::uuid $$;

select ok(gestor_private.tenant_uses_plan_jobs(pg_temp.a()) and not gestor_private.tenant_uses_plan_jobs(pg_temp.c()),
  'A é empresa de planos; C (veículos) não');

-- Rotina padrão nova: só empresa de planos.
select is(
  (select enabled::text || ':' || (configuration->>'staleDays') from gestor.scheduled_jobs
   where organization_id = pg_temp.a() and job_type = 'EXPIRE_STAGED_PORTFOLIO_IMPORTS'),
  'true:7',
  'empresa de planos ganha a rotina de limpeza com 7 dias'
);
select is(
  (select count(*)::integer from gestor.scheduled_jobs where organization_id = pg_temp.a()),
  13,
  'empresa de planos ganha a lista padrão inteira'
);
select is(
  (select count(*)::integer from gestor.scheduled_jobs
   where organization_id = pg_temp.c() and job_type = 'EXPIRE_STAGED_PORTFOLIO_IMPORTS'),
  0,
  'empresa de veículos (como o Celomar) não ganha a rotina'
);

-- Catálogo mínimo por empresa (telemedicina e funerário).
insert into gestor.products (id, organization_id, code, name, product_type, owner_code, provider_code) values
  ('00000000-0000-4000-8124-0000000005a1', pg_temp.a(), 'PGTAP_TELE', 'Telemedicina Exemplo', 'TELEMEDICINE', 'OWNER', 'MOBIMEDICAL'),
  ('00000000-0000-4000-8124-0000000005a2', pg_temp.a(), 'PGTAP_FUNERAL', 'Plano Exemplo', 'FUNERAL', 'OWNER', 'OWNER'),
  ('00000000-0000-4000-8124-0000000005b1', pg_temp.b(), 'PGTAP_TELE', 'Telemedicina Exemplo B', 'TELEMEDICINE', 'OWNER', 'MOBIMEDICAL');
insert into gestor.product_versions (id, organization_id, product_id, version, name, effective_from, status)
select gen_random_uuid(), p.organization_id, p.id, 1, 'Versão 1', current_date - 400, 'ACTIVE'
from gestor.products p where p.id::text like '00000000-0000-4000-8124-%';
insert into gestor.pricing_rules (id, organization_id, product_version_id, version, name, effective_from, status)
select gen_random_uuid(), v.organization_id, v.id, 1, 'Preço exemplo', current_date - 400, 'ACTIVE'
from gestor.product_versions v where v.product_id::text like '00000000-0000-4000-8124-%';
insert into gestor.offers (id, organization_id, code, name, offer_type, effective_from, status) values
  ('00000000-0000-4000-8124-0000000009a1', pg_temp.a(), 'PGTAP-J2-A', 'Oferta exemplo A', 'TELEMEDICINE_ONLY', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8124-0000000009b1', pg_temp.b(), 'PGTAP-J2-B', 'Oferta exemplo B', 'TELEMEDICINE_ONLY', current_date - 400, 'ACTIVE');

insert into gestor.people (id, organization_id, full_name) values
  ('00000000-0000-4000-8124-000000000101', pg_temp.a(), 'Pessoa Exemplo Um'),
  ('00000000-0000-4000-8124-000000000102', pg_temp.a(), 'Pessoa Exemplo Dois'),
  ('00000000-0000-4000-8124-000000000103', pg_temp.a(), 'Pessoa Exemplo Três'),
  ('00000000-0000-4000-8124-000000000104', pg_temp.a(), 'Pessoa Exemplo Quatro'),
  ('00000000-0000-4000-8124-000000000105', pg_temp.a(), 'Pessoa Exemplo Cinco'),
  ('00000000-0000-4000-8124-000000000201', pg_temp.b(), 'Pessoa Exemplo Beta');
insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('00000000-0000-4000-8124-0000000001a1', pg_temp.a(), 'Família Exemplo A', '00000000-0000-4000-8124-000000000101'),
  ('00000000-0000-4000-8124-0000000001b1', pg_temp.b(), 'Família Exemplo B', '00000000-0000-4000-8124-000000000201');

-- Pedido, item, contrato e assinatura de um produto da empresa.
create function pg_temp.sub(p_org uuid, p_household uuid, p_type text, p_status text, p_n text, p_ends date)
returns uuid language plpgsql as $$
declare
  v_prod uuid; v_ver uuid; v_rule uuid; v_offer uuid; v_order uuid; v_item uuid; v_ctr uuid; v_sub uuid;
begin
  select id into v_prod from gestor.products where organization_id = p_org and product_type = p_type;
  select id into v_ver from gestor.product_versions where product_id = v_prod;
  select id into v_rule from gestor.pricing_rules where product_version_id = v_ver;
  select id into v_offer from gestor.offers where organization_id = p_org;
  insert into gestor.orders (organization_id, household_id, offer_id, number, status, pricing_snapshot,
    total_first_cycle_cents, recurring_total_cents)
  values (p_org, p_household, v_offer, 'PGT-J2-ORD-' || p_n, 'ACTIVE', '{"exemplo":true}', 0, 0)
  returning id into v_order;
  insert into gestor.order_items (organization_id, order_id, product_id, product_version_id, pricing_rule_id,
    product_code, pricing_snapshot, first_cycle_cents, recurring_cents)
  values (p_org, v_order, v_prod, v_ver, v_rule, p_type, '{}', 0, 0)
  returning id into v_item;
  insert into gestor.contracts (organization_id, order_id, order_item_id, household_id, number, contract_type,
    status, template_snapshot, product_snapshot, pricing_snapshot)
  values (p_org, v_order, v_item, p_household, 'PGT-J2-CTR-' || p_n, p_type, 'ACTIVE', '{}', '{}', '{}')
  returning id into v_ctr;
  insert into gestor.subscriptions (organization_id, order_item_id, contract_id, household_id, product_id,
    product_version_id, product_code, status, starts_at, waiting_period_ends_at, billing_day,
    recurring_amount_cents, snapshot)
  values (p_org, v_item, v_ctr, p_household, v_prod, v_ver, p_type, p_status, current_date - 60, p_ends, 10, 0, '{}')
  returning id into v_sub;
  return v_sub;
end;
$$;
create function pg_temp.member(p_sub uuid, p_person uuid, p_status text, p_ends date) returns uuid language sql as $$
  insert into gestor.subscription_members (organization_id, subscription_id, person_id, role, relationship, status,
    waiting_period_ends_at)
  select s.organization_id, s.id, p_person, 'PRIMARY_HOLDER', 'TITULAR', p_status, p_ends
  from gestor.subscriptions s where s.id = p_sub
  returning id
$$;

create temporary table j2_subs (code text primary key, id uuid not null) on commit drop;
insert into j2_subs values
  -- s1: telemedicina em ativação, beneficiário sai da carência hoje.
  ('s1', pg_temp.sub(pg_temp.a(), '00000000-0000-4000-8124-0000000001a1', 'TELEMEDICINE', 'PROVISIONING', 's1', current_date - 1)),
  -- s2: telemedicina ativa, carência já cumprida, sem vida e sem conferência desde o fim.
  ('s2', pg_temp.sub(pg_temp.a(), '00000000-0000-4000-8124-0000000001a1', 'TELEMEDICINE', 'ACTIVE', 's2', current_date - 3)),
  -- s3: carência ainda correndo.
  ('s3', pg_temp.sub(pg_temp.a(), '00000000-0000-4000-8124-0000000001a1', 'TELEMEDICINE', 'PROVISIONING', 's3', current_date + 5)),
  -- s4: plano funerário em carência que termina.
  ('s4', pg_temp.sub(pg_temp.a(), '00000000-0000-4000-8124-0000000001a1', 'FUNERAL', 'WAITING_CARENCY', 's4', current_date - 1)),
  -- s5: telemedicina cancelada.
  ('s5', pg_temp.sub(pg_temp.a(), '00000000-0000-4000-8124-0000000001a1', 'TELEMEDICINE', 'CANCELLED', 's5', current_date - 1)),
  -- s6: telemedicina com a vida já ativa na EVA.
  ('s6', pg_temp.sub(pg_temp.a(), '00000000-0000-4000-8124-0000000001a1', 'TELEMEDICINE', 'ACTIVE', 's6', current_date - 10)),
  -- s7: outra empresa (B), carência que termina.
  ('s7', pg_temp.sub(pg_temp.b(), '00000000-0000-4000-8124-0000000001b1', 'TELEMEDICINE', 'PROVISIONING', 's7', current_date - 1));
create function pg_temp.s(p_code text) returns uuid language sql as $$ select id from j2_subs where code = p_code $$;

create temporary table j2_members (code text primary key, id uuid not null) on commit drop;
insert into j2_members values
  ('m1', pg_temp.member(pg_temp.s('s1'), '00000000-0000-4000-8124-000000000101', 'WAITING_CARENCY', current_date - 1)),
  ('m2', pg_temp.member(pg_temp.s('s2'), '00000000-0000-4000-8124-000000000102', 'ACTIVE', current_date - 3)),
  ('m3', pg_temp.member(pg_temp.s('s3'), '00000000-0000-4000-8124-000000000103', 'WAITING_CARENCY', current_date + 5)),
  ('m4', pg_temp.member(pg_temp.s('s4'), '00000000-0000-4000-8124-000000000104', 'WAITING_CARENCY', current_date - 1)),
  ('m5', pg_temp.member(pg_temp.s('s5'), '00000000-0000-4000-8124-000000000105', 'WAITING_CARENCY', current_date - 1)),
  ('m6', pg_temp.member(pg_temp.s('s6'), '00000000-0000-4000-8124-000000000101', 'ACTIVE', current_date - 10)),
  ('m7', pg_temp.member(pg_temp.s('s7'), '00000000-0000-4000-8124-000000000201', 'WAITING_CARENCY', current_date - 1));
create function pg_temp.m(p_code text) returns uuid language sql as $$ select id from j2_members where code = p_code $$;

insert into gestor.telemedicine_enrollments (organization_id, subscription_member_id, provider, external_id, idempotency_key, status)
values (pg_temp.a(), pg_temp.m('m6'), 'EVA', 'sg-member:' || pg_temp.m('m6')::text, 'eva-life:' || pg_temp.m('m6')::text, 'ACTIVE');

-- As conferências que a entrada dos beneficiários abriu já foram feitas há
-- um mês (a vida ficou esperando o fim da carência).
update gestor.telemedicine_life_jobs
set status = 'DONE', created_at = timezone('utc', now()) - interval '30 days'
where organization_id in (pg_temp.a(), pg_temp.b());

create function pg_temp.open_jobs(p_sub uuid) returns integer language sql as $$
  select count(*)::integer from gestor.telemedicine_life_jobs
  where subscription_id = p_sub and status in ('PENDING', 'RETRY') $$;
create function pg_temp.all_jobs(p_org uuid) returns integer language sql as $$
  select count(*)::integer from gestor.telemedicine_life_jobs where organization_id = p_org $$;

select is(
  (select count(*)::integer from gestor.telemedicine_life_jobs
   where organization_id in (pg_temp.a(), pg_temp.b()) and status in ('PENDING', 'RETRY')),
  0,
  'antes da rotina: nenhuma conferência aberta'
);

-- ---------------------------------------------------------------------------
-- END_WAITING_PERIODS
-- ---------------------------------------------------------------------------
create temporary table j2_run (n integer primary key, result jsonb, jobs_a integer) on commit drop;
insert into j2_run values (1, gestor_private.end_waiting_periods(pg_temp.a(), current_date), null);
update j2_run set jobs_a = pg_temp.all_jobs(pg_temp.a()) where n = 1;

select is((select (result->>'membersActivated')::integer from j2_run where n = 1), 3,
  'três beneficiários saem da carência (telemedicina, funerário e cancelada, como antes)');
select is((select (result->>'subscriptionsActivated')::integer from j2_run where n = 1), 1,
  'a assinatura funerária em carência fica ativa, como antes');
select is((select status from gestor.subscriptions where id = pg_temp.s('s4')), 'ACTIVE', 'funerário ativo');
select is((select status from gestor.subscription_members where id = pg_temp.m('m1')), 'ACTIVE', 'beneficiário da telemedicina ativo');
select is((select status from gestor.subscription_members where id = pg_temp.m('m3')), 'WAITING_CARENCY',
  'carência ainda correndo continua em carência');
select is((select (result->>'telemedicineChecksOpened')::integer from j2_run where n = 1), 2,
  'duas conferências de telemedicina abertas');
select is(pg_temp.open_jobs(pg_temp.s('s1')), 1, 'fim da carência abre a conferência da assinatura');
select is(pg_temp.open_jobs(pg_temp.s('s2')), 1, 'carência já cumprida sem vida e sem conferência também abre');
select is(
  (select trigger_source || ':' || trigger_event_type || ':' || trigger_ref || ':' || organization_id::text
   from gestor.telemedicine_life_jobs where subscription_id = pg_temp.s('s2') and status = 'PENDING'),
  'MEMBER:telemedicine.waiting_period.ended:' || current_date::text || ':' || pg_temp.a()::text,
  'conferência marcada como fim da carência, na empresa da assinatura'
);
select is(pg_temp.open_jobs(pg_temp.s('s3')), 0, 'carência correndo não abre conferência');
select is(pg_temp.open_jobs(pg_temp.s('s4')), 0, 'plano funerário não entra na fila');
-- Assinatura cancelada: a rotina não abre conferência de fim de carência. (O
-- gatilho da G26 em subscription_members já confere qualquer troca de
-- situação do beneficiário, e o worker só inativa vida de assinatura
-- cancelada; isso não muda.)
select is(
  (select count(*)::integer from gestor.telemedicine_life_jobs
   where subscription_id = pg_temp.s('s5') and trigger_event_type = 'telemedicine.waiting_period.ended'),
  0,
  'assinatura cancelada não abre conferência de fim de carência'
);
select is(
  (select string_agg(distinct trigger_event_type, ',') from gestor.telemedicine_life_jobs
   where subscription_id = pg_temp.s('s1') and status = 'PENDING'),
  'subscription_member.active',
  'na saída da carência o gatilho da G26 e a rotina caem na mesma conferência'
);
select is(pg_temp.open_jobs(pg_temp.s('s6')), 0, 'vida já ativa na EVA não abre conferência');
select is(pg_temp.open_jobs(pg_temp.s('s7')), 0, 'rotina da empresa A não abre conferência da empresa B');
select is((select status from gestor.subscription_members where id = pg_temp.m('m7')), 'WAITING_CARENCY',
  'beneficiário da empresa B não é tocado');

-- Rodar de novo no mesmo dia não duplica.
insert into j2_run values (2, gestor_private.end_waiting_periods(pg_temp.a(), current_date), pg_temp.all_jobs(pg_temp.a()));
select is((select jobs_a from j2_run where n = 2), (select jobs_a from j2_run where n = 1),
  'rodar de novo não cria conferência nova');
select is(pg_temp.open_jobs(pg_temp.s('s1')) + pg_temp.open_jobs(pg_temp.s('s2')), 2,
  'continua uma conferência aberta por assinatura');
select is((select (result->>'membersActivated')::integer from j2_run where n = 2), 0, 'ninguém mais sai da carência');

-- Conferências feitas: no dia seguinte não reabre (já houve conferência
-- depois do fim da carência).
update gestor.telemedicine_life_jobs set status = 'DONE'
where organization_id = pg_temp.a() and status in ('PENDING', 'RETRY');
insert into j2_run values (3, gestor_private.end_waiting_periods(pg_temp.a(), current_date + 1), pg_temp.all_jobs(pg_temp.a()));
select is((select (result->>'telemedicineChecksOpened')::integer from j2_run where n = 3), 0,
  'conferência já feita depois do fim da carência não reabre');
select is((select jobs_a from j2_run where n = 3), (select jobs_a from j2_run where n = 1),
  'nenhuma conferência nova no dia seguinte');

-- A rotina da empresa B abre só a conferência dela.
insert into j2_run values (4, gestor_private.end_waiting_periods(pg_temp.b(), current_date), pg_temp.all_jobs(pg_temp.a()));
select is(pg_temp.open_jobs(pg_temp.s('s7')), 1, 'rotina da empresa B abre a conferência dela');
select is((select jobs_a from j2_run where n = 4), (select jobs_a from j2_run where n = 1),
  'rotina da empresa B não mexe na fila da empresa A');

-- Empresa de veículos: nada de telemedicina.
select is((gestor_private.end_waiting_periods(pg_temp.c(), current_date)->>'telemedicineChecksOpened')::integer, 0,
  'empresa de veículos não abre conferência');

-- Pela rotina agendada (scheduled-jobs-worker -> run_safe_job_handler).
select is(
  (gestor_private.run_safe_job_handler((select id from gestor.scheduled_jobs
     where organization_id = pg_temp.a() and job_type = 'END_WAITING_PERIODS')) ? 'telemedicineChecksOpened'),
  true,
  'END_WAITING_PERIODS pela rotina devolve as conferências'
);

-- ---------------------------------------------------------------------------
-- Lotes da carteira preparados e nunca gravados
-- ---------------------------------------------------------------------------
create function pg_temp.hash(p_seed text) returns text language sql as $$
  select encode(digest('pgtap' || '-j2-' || p_seed, 'sha256'), 'hex') $$;
create function pg_temp.job(p_org uuid, p_n text) returns uuid language sql as $$
  select ('00000000-0000-4000-8124-0000' || p_n)::uuid $$;
create function pg_temp.batch(p_org uuid, p_n text, p_status text, p_staged_days integer) returns void
language sql as $$
  insert into gestor.import_jobs (id, organization_id, import_type, file_name, file_sha256, status, started_at)
  values (pg_temp.job(p_org, p_n), p_org, 'LUTO_PORTFOLIO', 'carteira-exemplo-' || p_n || '.csv', pg_temp.hash('arquivo-' || p_n),
          case when p_status = 'COMMITTED' then 'COMPLETED' else 'VALIDATED' end,
          timezone('utc', now()) - make_interval(days => p_staged_days));
  insert into gestor.luto_portfolio_imports (import_job_id, organization_id, status, families, contracts, staged_at,
    approved_at, committed_at, created_at)
  values (pg_temp.job(p_org, p_n), p_org, p_status, 1, 1,
          timezone('utc', now()) - make_interval(days => p_staged_days),
          case when p_status in ('APPROVED', 'COMMITTED') then timezone('utc', now()) - make_interval(days => p_staged_days - 1) end,
          case when p_status = 'COMMITTED' then timezone('utc', now()) - make_interval(days => p_staged_days - 1) end,
          timezone('utc', now()) - make_interval(days => p_staged_days));
$$;
create function pg_temp.family(p_org uuid, p_n text, p_code text, p_row integer, p_commit text) returns void
language sql as $$
  insert into gestor.luto_portfolio_import_families (organization_id, import_job_id, family_code, row_number, payload,
    family_fingerprint, holder_cpf_hash, contract_numbers, commit_status)
  values (p_org, pg_temp.job(p_org, p_n), p_code, p_row,
          case when p_commit = 'PENDING' then jsonb_build_object('familyCode', p_code,
            'holder', jsonb_build_object('cpfHash', pg_temp.hash(p_code), 'cpfCiphertext', 'v1.exemplo.' || md5(p_code))) end,
          'impressao-' || p_code, pg_temp.hash(p_code), array['CT-' || p_code], p_commit);
$$;

-- A: j1 preparado há 10 dias (expira); j2 há 2 dias (fica); j3 aprovado há
-- 20 dias (fica); j4 gravado (fica); j5 preparado de novo há 15 dias depois de
-- um desfazer, com uma família já gravada antes (só a não gravada é limpa).
-- B: jb preparado há 30 dias (outra empresa: fica).
select pg_temp.batch(pg_temp.a(), '0000a001', 'STAGED', 10);
select pg_temp.family(pg_temp.a(), '0000a001', 'FAM-J1-1', 2, 'PENDING');
select pg_temp.family(pg_temp.a(), '0000a001', 'FAM-J1-2', 3, 'PENDING');
select pg_temp.batch(pg_temp.a(), '0000a002', 'STAGED', 2);
select pg_temp.family(pg_temp.a(), '0000a002', 'FAM-J2-1', 2, 'PENDING');
select pg_temp.batch(pg_temp.a(), '0000a003', 'APPROVED', 20);
select pg_temp.family(pg_temp.a(), '0000a003', 'FAM-J3-1', 2, 'PENDING');
select pg_temp.batch(pg_temp.a(), '0000a004', 'COMMITTED', 30);
select pg_temp.family(pg_temp.a(), '0000a004', 'FAM-J4-1', 2, 'IMPORTED');
select pg_temp.batch(pg_temp.a(), '0000a005', 'STAGED', 15);
select pg_temp.family(pg_temp.a(), '0000a005', 'FAM-J5-1', 2, 'IMPORTED');
select pg_temp.family(pg_temp.a(), '0000a005', 'FAM-J5-2', 3, 'PENDING');
select pg_temp.batch(pg_temp.b(), '0000b001', 'STAGED', 30);
select pg_temp.family(pg_temp.b(), '0000b001', 'FAM-JB-1', 2, 'PENDING');
insert into gestor.luto_portfolio_import_links (organization_id, entity_kind, external_code, fingerprint, entity_id, import_job_id)
values (pg_temp.a(), 'FAMILY', 'FAM-J4-1', 'impressao-FAM-J4-1', '00000000-0000-4000-8124-0000000001a1',
        pg_temp.job(pg_temp.a(), '0000a004'));

create function pg_temp.import_status(p_n text) returns text language sql as $$
  select status from gestor.luto_portfolio_imports where import_job_id = ('00000000-0000-4000-8124-0000' || p_n)::uuid $$;
create function pg_temp.with_data(p_n text) returns integer language sql as $$
  select count(*)::integer from gestor.luto_portfolio_import_families
  where import_job_id = ('00000000-0000-4000-8124-0000' || p_n)::uuid
    and (payload is not null or holder_cpf_hash is not null) $$;
create function pg_temp.audits(p_org uuid) returns integer language sql as $$
  select count(*)::integer from gestor.audit_logs
  where organization_id = p_org and table_name = 'luto_portfolio_imports'
    and source = 'LUTO_IMPORT' and new_data->>'status' = 'EXPIRED' $$;

create temporary table j2_clean (n integer primary key, result jsonb) on commit drop;
insert into j2_clean values (1, gestor_private.expire_stale_luto_portfolio_imports(pg_temp.a(), null, null));

select is((select (result->>'staleDays')::integer from j2_clean where n = 1), 7, 'sem configuração: 7 dias');
select is((select (result->>'expired')::integer from j2_clean where n = 1), 2, 'dois lotes parados expiram');
select is((select (result->>'familiesCleared')::integer from j2_clean where n = 1), 3,
  'três famílias não gravadas perdem os dados de preparo');
select is(pg_temp.import_status('0000a001'), 'EXPIRED', 'lote preparado há 10 dias fica EXPIRED');
select is(pg_temp.with_data('0000a001'), 0, 'dados protegidos do lote expirado apagados (payload e resumo do CPF)');
select is(
  (select count(*)::integer from gestor.luto_portfolio_import_families
   where import_job_id = pg_temp.job(pg_temp.a(), '0000a001') and family_fingerprint like 'impressao-%'),
  2,
  'famílias do lote expirado continuam registradas, só sem dado pessoal'
);
select ok(
  (select expired_at is not null and summary->'expired'->>'familiesCleared' = '2'
   from gestor.luto_portfolio_imports where import_job_id = pg_temp.job(pg_temp.a(), '0000a001')),
  'lote expirado guarda quando e quantas famílias foram limpas'
);
select is((select status from gestor.import_jobs where id = pg_temp.job(pg_temp.a(), '0000a001')), 'CANCELLED',
  'import_jobs do lote expirado fica CANCELLED');
select is(pg_temp.import_status('0000a002'), 'STAGED', 'lote recente continua preparado');
select is(pg_temp.with_data('0000a002'), 1, 'lote recente mantém os dados de preparo');
select is(pg_temp.import_status('0000a003'), 'APPROVED', 'lote aprovado não expira');
select is(pg_temp.with_data('0000a003'), 1, 'lote aprovado mantém os dados');
select is(pg_temp.import_status('0000a004'), 'COMMITTED', 'lote gravado não muda');
select ok(
  (select holder_cpf_hash is not null and commit_status = 'IMPORTED' from gestor.luto_portfolio_import_families
   where import_job_id = pg_temp.job(pg_temp.a(), '0000a004')),
  'família gravada do lote gravado fica intacta'
);
select is(
  (select status from gestor.luto_portfolio_import_links where import_job_id = pg_temp.job(pg_temp.a(), '0000a004')),
  'ACTIVE',
  'o que já foi gravado (livro da importação) não muda'
);
select is((select status from gestor.import_jobs where id = pg_temp.job(pg_temp.a(), '0000a004')), 'COMPLETED',
  'import_jobs do lote gravado não muda');
select is(pg_temp.import_status('0000a005'), 'EXPIRED', 'lote preparado de novo e parado também expira');
select ok(
  (select holder_cpf_hash is not null from gestor.luto_portfolio_import_families
   where import_job_id = pg_temp.job(pg_temp.a(), '0000a005') and family_code = 'FAM-J5-1'),
  'família já gravada antes não é tocada'
);
select ok(
  (select payload is null and holder_cpf_hash is null from gestor.luto_portfolio_import_families
   where import_job_id = pg_temp.job(pg_temp.a(), '0000a005') and family_code = 'FAM-J5-2'),
  'família não gravada do mesmo lote é limpa'
);
select is(pg_temp.import_status('0000b001'), 'STAGED', 'lote da outra empresa não é tocado');
select is(pg_temp.with_data('0000b001'), 1, 'dados da outra empresa continuam');
select is(pg_temp.audits(pg_temp.a()), 2, 'cada lote expirado fica na auditoria');
select ok(
  (select bool_and(metadata->>'reason' = 'STAGED_TOO_LONG' and actor_profile_id is null and old_data->>'status' = 'STAGED')
   from gestor.audit_logs
   where organization_id = pg_temp.a() and table_name = 'luto_portfolio_imports' and new_data->>'status' = 'EXPIRED'),
  'auditoria diz o motivo e a situação anterior'
);

-- Rodar de novo não faz nada.
insert into j2_clean values (2, gestor_private.expire_stale_luto_portfolio_imports(pg_temp.a(), null, null));
select is((select (result->>'expired')::integer from j2_clean where n = 2), 0, 'rodar de novo não expira nada');
select is(pg_temp.audits(pg_temp.a()), 2, 'nem registra auditoria de novo');

-- Aprovar um lote expirado é recusado (precisa preparar de novo).
select is(
  (select count(*)::integer from gestor.luto_portfolio_imports
   where organization_id = pg_temp.a() and status = 'EXPIRED' and approved_at is null),
  2,
  'lote expirado fica fora da aprovação (situação diferente de STAGED)'
);

-- Configurável na rotina: com 1 dia, o lote de 2 dias também expira.
update gestor.scheduled_jobs set configuration = configuration || '{"staleDays":1}'::jsonb
where organization_id = pg_temp.a() and job_type = 'EXPIRE_STAGED_PORTFOLIO_IMPORTS';
insert into j2_clean values (3, gestor_private.run_safe_job_handler((select id from gestor.scheduled_jobs
  where organization_id = pg_temp.a() and job_type = 'EXPIRE_STAGED_PORTFOLIO_IMPORTS')));
select is((select (result->>'staleDays')::integer || ':' || (result->>'expired') from j2_clean where n = 3), '1:1',
  'rotina usa os dias da configuração');
select is(pg_temp.import_status('0000a002'), 'EXPIRED', 'lote de 2 dias expira com a configuração de 1 dia');

-- Empresa de veículos (como o Celomar): a limpeza não age.
select is(gestor_private.expire_stale_luto_portfolio_imports(pg_temp.c(), null, null)->>'skipped', 'NOT_PLAN_TENANT',
  'empresa de veículos fica de fora');
select throws_ok(
  $$select gestor_private.expire_stale_luto_portfolio_imports(null, null, null)$$,
  '22023', null, 'empresa obrigatória'
);

select * from finish();
rollback;
