-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/118_telemedicine_eva.test.sql
-- G26 / L26: vidas da telemedicina pela EVA (migration 202610200120).
--
-- Prova que:
--   * a fila telemedicine_life_jobs e as funções são só do servidor
--     (service_role); anon e authenticated não leem nem executam;
--   * os eventos da cobrança (G15) abrem a conferência da assinatura de
--     telemedicina, e avisos repetidos se juntam numa só conferência aberta;
--   * um dependente que sai também abre a conferência, sem evento;
--   * evento de uma empresa nunca abre conferência de assinatura de outra;
--     empresa sem telemedicina (Celomar, veículos) e plano funerário não
--     entram na fila;
--   * o retrato da assinatura só sai para a empresa dona, com o titular
--     primeiro, o id estável da vida e se a pessoa tem CPF (sem o CPF);
--   * a mesma pessoa ativa em outra assinatura aparece como activeElsewhere;
--   * o resultado grava os status da tela da L7, sem CPF, sem duplicar o
--     histórico, e leva a assinatura em ativação para ACTIVE;
--   * resultado de beneficiário de outra empresa é recusado.
--
-- Dados fictícios. Roda como postgres; o papel do servidor é simulado com
-- "set local role service_role".
begin;
set local timezone to 'UTC';
select plan(49);

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------
select has_table('gestor', 'telemedicine_life_jobs', 'fila de vidas existe');
select ok((select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'gestor' and c.relname = 'telemedicine_life_jobs'), 'fila com RLS ligada');
select ok(
  not has_table_privilege('anon', 'gestor.telemedicine_life_jobs', 'select')
  and not has_table_privilege('authenticated', 'gestor.telemedicine_life_jobs', 'select')
  and not has_table_privilege('authenticated', 'gestor.telemedicine_life_jobs', 'insert')
  and has_table_privilege('service_role', 'gestor.telemedicine_life_jobs', 'select'),
  'só o servidor lê e escreve a fila'
);
select has_function('gestor', 'claim_telemedicine_life_jobs', array['text', 'integer'], 'worker pega a fila');
select has_function('gestor', 'telemedicine_life_snapshot', array['uuid', 'uuid'], 'retrato da assinatura existe');
select has_function('gestor', 'record_telemedicine_life_results', array['uuid', 'uuid', 'jsonb', 'text'], 'gravação do resultado existe');
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.oid in (
       'gestor.claim_telemedicine_life_jobs(text,integer)'::regprocedure,
       'gestor.telemedicine_life_snapshot(uuid,uuid)'::regprocedure,
       'gestor.record_telemedicine_life_results(uuid,uuid,jsonb,text)'::regprocedure,
       'gestor_private.enqueue_telemedicine_life_job(uuid,uuid,text,text,text)'::regprocedure,
       'gestor_private.telemedicine_outbox_life_job()'::regprocedure,
       'gestor_private.telemedicine_member_life_job()'::regprocedure)
     and p.prosecdef
     and 'search_path=""' = any(p.proconfig)),
  6,
  'as seis funções rodam como SECURITY DEFINER com search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.claim_telemedicine_life_jobs(text,integer)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.claim_telemedicine_life_jobs(text,integer)', 'execute')
  and not has_function_privilege('anon', 'gestor.telemedicine_life_snapshot(uuid,uuid)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.telemedicine_life_snapshot(uuid,uuid)', 'execute')
  and not has_function_privilege('anon', 'gestor.record_telemedicine_life_results(uuid,uuid,jsonb,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor.record_telemedicine_life_results(uuid,uuid,jsonb,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.enqueue_telemedicine_life_job(uuid,uuid,text,text,text)', 'execute')
  and has_function_privilege('service_role', 'gestor.claim_telemedicine_life_jobs(text,integer)', 'execute')
  and has_function_privilege('service_role', 'gestor.telemedicine_life_snapshot(uuid,uuid)', 'execute')
  and has_function_privilege('service_role', 'gestor.record_telemedicine_life_results(uuid,uuid,jsonb,text)', 'execute'),
  'só o servidor executa as funções da fila'
);
select has_trigger('gestor', 'integration_outbox', 'integration_outbox_telemedicine_life_job', 'gatilho nos eventos da cobrança');
select has_trigger('gestor', 'subscription_members', 'subscription_members_telemedicine_life_job', 'gatilho na saída do beneficiário');

-- ---------------------------------------------------------------------------
-- Dados fictícios (como postgres, sem RLS)
-- ---------------------------------------------------------------------------
-- A: planos com telemedicina (como a Luto). B: outra empresa com telemedicina.
-- C: só veículos (como o Celomar).
insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('00000000-0000-4000-8118-0000000000a1', 'Plano Vidas A Ltda', 'Vidas A', 'pgtap-vidas-a'),
  ('00000000-0000-4000-8118-0000000000a2', 'Plano Vidas B Ltda', 'Vidas B', 'pgtap-vidas-b'),
  ('00000000-0000-4000-8118-0000000000a3', 'Revenda Vidas C Ltda', 'Vidas C', 'pgtap-vidas-c');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('00000000-0000-4000-8118-0000000000f1', '00000000-0000-4000-8118-0000000000a1', 'pgtap-vidas-a', 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000000f2', '00000000-0000-4000-8118-0000000000a2', 'pgtap-vidas-b', 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000000f3', '00000000-0000-4000-8118-0000000000a3', 'pgtap-vidas-c', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('00000000-0000-4000-8118-0000000000f1', '00000000-0000-4000-8118-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('00000000-0000-4000-8118-0000000000f1', '00000000-0000-4000-8118-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('00000000-0000-4000-8118-0000000000f2', '00000000-0000-4000-8118-0000000000a2', 'telemedicine', 'OVERRIDE'),
  ('00000000-0000-4000-8118-0000000000f3', '00000000-0000-4000-8118-0000000000a3', 'vehicle_sales', 'OVERRIDE');

-- Titular e adulto com CPF (resumo e cópia cifrada fictícios); criança sem CPF.
insert into gestor.people (id, organization_id, full_name, cpf_hash, cpf_last4, encrypted_private_data) values
  ('00000000-0000-4000-8118-000000000111', '00000000-0000-4000-8118-0000000000a1', 'Titular Exemplo Alfa', 'resumo-ficticio-111', '0001', 'v1.cifrado-ficticio-111'),
  ('00000000-0000-4000-8118-000000000112', '00000000-0000-4000-8118-0000000000a1', 'Adulto Exemplo Alfa', 'resumo-ficticio-112', '0002', 'v1.cifrado-ficticio-112'),
  ('00000000-0000-4000-8118-000000000113', '00000000-0000-4000-8118-0000000000a1', 'Criança Exemplo Alfa', null, null, null),
  ('00000000-0000-4000-8118-000000000131', '00000000-0000-4000-8118-0000000000a2', 'Titular Exemplo Gama', 'resumo-ficticio-131', '0004', 'v1.cifrado-ficticio-131');

insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('00000000-0000-4000-8118-0000000001a1', '00000000-0000-4000-8118-0000000000a1', 'Família Alfa', '00000000-0000-4000-8118-000000000111'),
  ('00000000-0000-4000-8118-0000000001a3', '00000000-0000-4000-8118-0000000000a2', 'Família Gama', '00000000-0000-4000-8118-000000000131');

insert into gestor.products (id, organization_id, code, name, product_type, owner_code, provider_code) values
  ('00000000-0000-4000-8118-0000000005a1', '00000000-0000-4000-8118-0000000000a1', 'PGTAP_TELE', 'Telemedicina Exemplo', 'TELEMEDICINE', 'OWNER', 'MOBIMEDICAL'),
  ('00000000-0000-4000-8118-0000000005a2', '00000000-0000-4000-8118-0000000000a1', 'PGTAP_FUNERAL', 'Plano Exemplo', 'FUNERAL', 'OWNER', 'OWNER'),
  ('00000000-0000-4000-8118-0000000005a3', '00000000-0000-4000-8118-0000000000a2', 'PGTAP_TELE', 'Telemedicina Gama', 'TELEMEDICINE', 'OWNER', 'MOBIMEDICAL');
insert into gestor.product_versions (id, organization_id, product_id, version, name, effective_from, status) values
  ('00000000-0000-4000-8118-0000000006a1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000005a1', 1, 'Versão 1', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000006a2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000005a2', 1, 'Versão 1', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000006a3', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-0000000005a3', 1, 'Versão 1', current_date - 400, 'ACTIVE');
insert into gestor.pricing_rules (id, organization_id, product_version_id, version, name, effective_from, status) values
  ('00000000-0000-4000-8118-0000000007a1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000006a1', 1, 'Preço exemplo', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000007a2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000006a2', 1, 'Preço exemplo', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000007a3', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-0000000006a3', 1, 'Preço exemplo', current_date - 400, 'ACTIVE');
insert into gestor.offers (id, organization_id, code, name, offer_type, effective_from, status) values
  ('00000000-0000-4000-8118-0000000009a1', '00000000-0000-4000-8118-0000000000a1', 'PGTAP-VIDAS-A', 'Oferta exemplo A', 'TELEMEDICINE_ONLY', current_date - 400, 'ACTIVE'),
  ('00000000-0000-4000-8118-0000000009a2', '00000000-0000-4000-8118-0000000000a2', 'PGTAP-VIDAS-B', 'Oferta exemplo B', 'TELEMEDICINE_ONLY', current_date - 400, 'ACTIVE');

-- Pedidos: ba1 = telemedicina da família Alfa; ba2 = funerário da Alfa;
-- ba3 = segunda telemedicina com o mesmo titular; bb1 = telemedicina da Gama (B).
insert into gestor.orders (
  id, organization_id, household_id, offer_id, number, status, pricing_snapshot,
  total_first_cycle_cents, recurring_total_cents
) values
  ('00000000-0000-4000-8118-000000000ba1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000001a1',
   '00000000-0000-4000-8118-0000000009a1', 'PGT-VIDAS-ORD-A1', 'PARTIALLY_ACTIVE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8118-000000000ba2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000001a1',
   '00000000-0000-4000-8118-0000000009a1', 'PGT-VIDAS-ORD-A2', 'ACTIVE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8118-000000000ba3', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-0000000001a1',
   '00000000-0000-4000-8118-0000000009a1', 'PGT-VIDAS-ORD-A3', 'ACTIVE', '{"exemplo":true}', 0, 0),
  ('00000000-0000-4000-8118-000000000bb1', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-0000000001a3',
   '00000000-0000-4000-8118-0000000009a2', 'PGT-VIDAS-ORD-B1', 'ACTIVE', '{"exemplo":true}', 0, 0);
insert into gestor.order_items (
  id, organization_id, order_id, product_id, product_version_id, pricing_rule_id, product_code,
  pricing_snapshot, first_cycle_cents, recurring_cents
) values
  ('00000000-0000-4000-8118-000000000ca1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ba1',
   '00000000-0000-4000-8118-0000000005a1', '00000000-0000-4000-8118-0000000006a1', '00000000-0000-4000-8118-0000000007a1', 'TELEMEDICINE', '{}', 0, 0),
  ('00000000-0000-4000-8118-000000000ca2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ba2',
   '00000000-0000-4000-8118-0000000005a2', '00000000-0000-4000-8118-0000000006a2', '00000000-0000-4000-8118-0000000007a2', 'FUNERAL', '{}', 0, 0),
  ('00000000-0000-4000-8118-000000000ca3', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ba3',
   '00000000-0000-4000-8118-0000000005a1', '00000000-0000-4000-8118-0000000006a1', '00000000-0000-4000-8118-0000000007a1', 'TELEMEDICINE', '{}', 0, 0),
  ('00000000-0000-4000-8118-000000000cb1', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-000000000bb1',
   '00000000-0000-4000-8118-0000000005a3', '00000000-0000-4000-8118-0000000006a3', '00000000-0000-4000-8118-0000000007a3', 'TELEMEDICINE', '{}', 0, 0);
insert into gestor.contracts (
  id, organization_id, order_id, order_item_id, household_id, number, contract_type, status,
  template_snapshot, product_snapshot, pricing_snapshot
) values
  ('00000000-0000-4000-8118-000000000da1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ba1',
   '00000000-0000-4000-8118-000000000ca1', '00000000-0000-4000-8118-0000000001a1', 'PGT-VIDAS-CTR-A1', 'TELEMEDICINE', 'ACTIVE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8118-000000000da2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ba2',
   '00000000-0000-4000-8118-000000000ca2', '00000000-0000-4000-8118-0000000001a1', 'PGT-VIDAS-CTR-A2', 'FUNERAL', 'ACTIVE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8118-000000000da3', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ba3',
   '00000000-0000-4000-8118-000000000ca3', '00000000-0000-4000-8118-0000000001a1', 'PGT-VIDAS-CTR-A3', 'TELEMEDICINE', 'ACTIVE', '{}', '{}', '{}'),
  ('00000000-0000-4000-8118-000000000db1', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-000000000bb1',
   '00000000-0000-4000-8118-000000000cb1', '00000000-0000-4000-8118-0000000001a3', 'PGT-VIDAS-CTR-B1', 'TELEMEDICINE', 'ACTIVE', '{}', '{}', '{}');
insert into gestor.subscriptions (
  id, organization_id, order_item_id, contract_id, household_id, product_id, product_version_id,
  product_code, status, starts_at, waiting_period_ends_at, billing_day, recurring_amount_cents, snapshot
) values
  ('00000000-0000-4000-8118-000000000ea1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ca1',
   '00000000-0000-4000-8118-000000000da1', '00000000-0000-4000-8118-0000000001a1', '00000000-0000-4000-8118-0000000005a1',
   '00000000-0000-4000-8118-0000000006a1', 'TELEMEDICINE', 'PENDING_PAYMENT', null, null, 10, 0, '{}'),
  ('00000000-0000-4000-8118-000000000ea2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ca2',
   '00000000-0000-4000-8118-000000000da2', '00000000-0000-4000-8118-0000000001a1', '00000000-0000-4000-8118-0000000005a2',
   '00000000-0000-4000-8118-0000000006a2', 'FUNERAL', 'ACTIVE', current_date - 60, current_date + 30, 10, 0, '{}'),
  ('00000000-0000-4000-8118-000000000ea3', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ca3',
   '00000000-0000-4000-8118-000000000da3', '00000000-0000-4000-8118-0000000001a1', '00000000-0000-4000-8118-0000000005a1',
   '00000000-0000-4000-8118-0000000006a1', 'TELEMEDICINE', 'PENDING_PAYMENT', null, null, 10, 0, '{}'),
  ('00000000-0000-4000-8118-000000000eb1', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-000000000cb1',
   '00000000-0000-4000-8118-000000000db1', '00000000-0000-4000-8118-0000000001a3', '00000000-0000-4000-8118-0000000005a3',
   '00000000-0000-4000-8118-0000000006a3', 'TELEMEDICINE', 'ACTIVE', current_date - 60, current_date - 60, 10, 0, '{}');

-- Beneficiários entram PENDING, como na venda (L5): nenhuma conferência ainda.
insert into gestor.subscription_members (id, organization_id, subscription_id, person_id, role, relationship, status) values
  ('00000000-0000-4000-8118-000000000fa2', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ea1',
   '00000000-0000-4000-8118-000000000112', 'DEPENDENT', 'CONJUGE', 'PENDING'),
  ('00000000-0000-4000-8118-000000000fa1', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ea1',
   '00000000-0000-4000-8118-000000000111', 'PRIMARY_HOLDER', 'TITULAR', 'PENDING'),
  ('00000000-0000-4000-8118-000000000fa3', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ea1',
   '00000000-0000-4000-8118-000000000113', 'DEPENDENT', 'FILHO', 'PENDING'),
  ('00000000-0000-4000-8118-000000000fa4', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ea2',
   '00000000-0000-4000-8118-000000000111', 'PRIMARY_HOLDER', 'TITULAR', 'ACTIVE'),
  ('00000000-0000-4000-8118-000000000fa5', '00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ea3',
   '00000000-0000-4000-8118-000000000111', 'PRIMARY_HOLDER', 'TITULAR', 'PENDING'),
  ('00000000-0000-4000-8118-000000000fb1', '00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-000000000eb1',
   '00000000-0000-4000-8118-000000000131', 'PRIMARY_HOLDER', 'TITULAR', 'PENDING');

select is((select count(*)::integer from gestor.telemedicine_life_jobs), 0, 'venda sozinha não abre conferência');

-- Contagem de conferências abertas por assinatura.
create function pg_temp.open_jobs(sub uuid) returns integer language sql as $$
  select count(*)::integer from gestor.telemedicine_life_jobs
  where subscription_id = sub and status in ('PENDING', 'RETRY') $$;
create function pg_temp.outbox(org uuid, event_type text, sub uuid) returns void language sql as $$
  insert into gestor.integration_outbox (organization_id, destination, event_type, aggregate_type, aggregate_id, correlation_id, payload)
  values (org, 'EVA', event_type, 'subscription', sub, sub,
          jsonb_build_object('eventType', event_type, 'subscriptionId', sub, 'lives', '[]'::jsonb)) $$;

-- ---------------------------------------------------------------------------
-- Eventos da cobrança (G15) abrem a conferência
-- ---------------------------------------------------------------------------
-- Pagamento confirmado (G15, 202610200020): assinatura em ativação.
update gestor.subscriptions set status = 'PROVISIONING' where id = '00000000-0000-4000-8118-000000000ea1';
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a1', 'telemedicine.subscription.provisioning.v1', '00000000-0000-4000-8118-000000000ea1');
select is(pg_temp.open_jobs('00000000-0000-4000-8118-000000000ea1'), 1, 'pagamento confirmado abre a conferência');
select is(
  (select trigger_source || ':' || trigger_event_type from gestor.telemedicine_life_jobs
   where subscription_id = '00000000-0000-4000-8118-000000000ea1'),
  'OUTBOX:telemedicine.subscription.provisioning.v1',
  'conferência guarda o evento que a abriu'
);
select is(
  (select organization_id from gestor.telemedicine_life_jobs where subscription_id = '00000000-0000-4000-8118-000000000ea1'),
  '00000000-0000-4000-8118-0000000000a1'::uuid,
  'conferência presa à empresa do evento'
);

-- Beneficiários ficam ativos (G15) e o mesmo aviso chega de novo: junta.
update gestor.subscription_members set status = 'ACTIVE'
where subscription_id = '00000000-0000-4000-8118-000000000ea1';
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a1', 'telemedicine.subscription.provisioning.v1', '00000000-0000-4000-8118-000000000ea1');
select is(pg_temp.open_jobs('00000000-0000-4000-8118-000000000ea1'), 1, 'avisos repetidos ficam numa conferência só');

-- Evento da empresa B apontando para a assinatura da empresa A: ignorado.
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a2', 'telemedicine.subscription.suspended.v1', '00000000-0000-4000-8118-000000000ea1');
select is(
  (select count(*)::integer from gestor.telemedicine_life_jobs where organization_id = '00000000-0000-4000-8118-0000000000a2'),
  0,
  'empresa B não abre conferência na assinatura da empresa A'
);

-- Plano funerário e empresa de veículos não entram na fila.
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a1', 'subscription.cancelled.v1', '00000000-0000-4000-8118-000000000ea2');
select is(pg_temp.open_jobs('00000000-0000-4000-8118-000000000ea2'), 0, 'cancelamento do funerário não mexe na telemedicina');
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a3', 'subscription.cancelled.v1', '00000000-0000-4000-8118-000000000ea1');
insert into gestor.integration_outbox (organization_id, destination, event_type, aggregate_type, aggregate_id, correlation_id, payload)
values ('00000000-0000-4000-8118-0000000000a3', 'EVA', 'billing.payment.confirmed.v1', 'order',
        '00000000-0000-4000-8118-000000000bb1', '00000000-0000-4000-8118-000000000bb1', '{}');
select is(
  (select count(*)::integer from gestor.telemedicine_life_jobs where organization_id = '00000000-0000-4000-8118-0000000000a3'),
  0,
  'empresa de veículos (Celomar) não entra na fila'
);

-- Sem o módulo telemedicine, nada entra (mesmo com assinatura de telemedicina).
update gestor.tenant_module_entitlements set enabled = false
where organization_id = '00000000-0000-4000-8118-0000000000a2' and module_code = 'telemedicine';
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a2', 'telemedicine.subscription.provisioning.v1', '00000000-0000-4000-8118-000000000eb1');
select is(pg_temp.open_jobs('00000000-0000-4000-8118-000000000eb1'), 0, 'empresa sem o módulo telemedicine não entra na fila');
update gestor.tenant_module_entitlements set enabled = true
where organization_id = '00000000-0000-4000-8118-0000000000a2' and module_code = 'telemedicine';

-- ---------------------------------------------------------------------------
-- O worker pega a fila
-- ---------------------------------------------------------------------------
set local role service_role;
create temp table claimed on commit drop as
  select * from gestor.claim_telemedicine_life_jobs('pgtap-118', 10);
select is((select count(*)::integer from claimed), 1, 'worker pega a conferência aberta');
select is(
  (select status || ':' || attempts::text || ':' || locked_by from claimed),
  'PROCESSING:1:pgtap-118',
  'conferência fica em andamento, com a tentativa e o worker'
);
select is(
  (select count(*)::integer from gestor.claim_telemedicine_life_jobs('pgtap-118-b', 10)),
  0,
  'a mesma conferência não é pega duas vezes'
);

-- ---------------------------------------------------------------------------
-- Retrato da assinatura
-- ---------------------------------------------------------------------------
select is(
  gestor.telemedicine_life_snapshot('00000000-0000-4000-8118-0000000000a2', '00000000-0000-4000-8118-000000000ea1'),
  null,
  'empresa B não lê a assinatura da empresa A'
);
create temp table snap on commit drop as
  select gestor.telemedicine_life_snapshot('00000000-0000-4000-8118-0000000000a1', '00000000-0000-4000-8118-000000000ea1') as s;
select is((select s->>'tenantSlug' from snap), 'pgtap-vidas-a', 'retrato traz o tenant da empresa');
select is((select (s->>'telemedicineEnabled')::boolean from snap), true, 'empresa com telemedicina');
select is((select s #>> '{subscription,status}' from snap), 'PROVISIONING', 'assinatura em ativação');
select is(
  (select jsonb_agg(m->>'role') from snap, jsonb_array_elements(s->'members') m),
  '["PRIMARY_HOLDER", "DEPENDENT", "DEPENDENT"]'::jsonb,
  'titular primeiro'
);
select is(
  (select s #>> '{members,0,externalLifeId}' from snap),
  'sg-member:00000000-0000-4000-8118-000000000fa1',
  'id estável da vida, sem CPF nem nome'
);
select is(
  (select jsonb_agg((m->>'hasCpf')::boolean) from snap, jsonb_array_elements(s->'members') m),
  '[true, true, false]'::jsonb,
  'sabe quem tem CPF; a criança não tem'
);
select ok(
  (select s::text from snap) !~ 'cifrado-ficticio' and (select s::text from snap) !~ 'resumo-ficticio',
  'retrato não traz o CPF nem o resumo'
);

-- ---------------------------------------------------------------------------
-- Resultado
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select gestor.record_telemedicine_life_results('00000000-0000-4000-8118-0000000000a2',
      '00000000-0000-4000-8118-000000000ea1', '[]'::jsonb, 'pgtap')$$, '42501', null, 'empresa B não grava resultado na assinatura da empresa A');
select throws_ok(
  $$select gestor.record_telemedicine_life_results('00000000-0000-4000-8118-0000000000a1',
      '00000000-0000-4000-8118-000000000ea1',
      '[{"subscriptionMemberId":"00000000-0000-4000-8118-000000000fb1","status":"ACTIVE"}]'::jsonb, 'pgtap')$$, '42501', null, 'beneficiário de outra empresa é recusado');
select throws_ok(
  $$select gestor.record_telemedicine_life_results('00000000-0000-4000-8118-0000000000a1',
      '00000000-0000-4000-8118-000000000ea1',
      '[{"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa1","status":"ATIVO"}]'::jsonb, 'pgtap')$$, '22023', null, 'status fora da lista da tela é recusado');

-- Em ativação (antes da resposta da EVA).
select lives_ok(
  $$select gestor.record_telemedicine_life_results('00000000-0000-4000-8118-0000000000a1',
      '00000000-0000-4000-8118-000000000ea1',
      '[{"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa1","externalLifeId":"sg-member:00000000-0000-4000-8118-000000000fa1","action":"ACTIVATE","status":"PROVISIONING","role":"HOLDER"},
        {"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa2","externalLifeId":"sg-member:00000000-0000-4000-8118-000000000fa2","action":"ACTIVATE","status":"PROVISIONING","role":"DEPENDENT"},
        {"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa3","externalLifeId":"sg-member:00000000-0000-4000-8118-000000000fa3","action":"ACTIVATE","status":"PROVISIONING","role":"DEPENDENT"}]'::jsonb,
      'pgtap-118')$$,
  'marca as vidas em ativação'
);
select is(
  (select string_agg(te.status, ',' order by te.subscription_member_id) from gestor.telemedicine_enrollments te
   join gestor.subscription_members sm on sm.id = te.subscription_member_id
   where sm.subscription_id = '00000000-0000-4000-8118-000000000ea1'),
  'PROVISIONING,PROVISIONING,PROVISIONING',
  'tela da L7 mostra "em ativação"'
);
select is(
  (select status from gestor.subscriptions where id = '00000000-0000-4000-8118-000000000ea1'),
  'PROVISIONING',
  'assinatura segue em ativação enquanto a EVA não responde'
);

-- Resposta da EVA: titular e adulto com CPF, criança sem CPF.
create function pg_temp.activated() returns jsonb language sql as $$
  select '[{"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa1","externalLifeId":"sg-member:00000000-0000-4000-8118-000000000fa1","action":"ACTIVATE","status":"ACTIVE","hasCpf":true,"role":"HOLDER","evaResult":"ACTIVATED","firstAccessUrlCiphertext":"v1.link-ficticio","eventId":"eva:pgtap:1:0:fa1"},
           {"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa2","externalLifeId":"sg-member:00000000-0000-4000-8118-000000000fa2","action":"ACTIVATE","status":"ACTIVE","hasCpf":true,"role":"DEPENDENT","evaResult":"ACTIVATED","eventId":"eva:pgtap:1:0:fa2"},
           {"subscriptionMemberId":"00000000-0000-4000-8118-000000000fa3","externalLifeId":"sg-member:00000000-0000-4000-8118-000000000fa3","action":"ACTIVATE","status":"ACTIVE","hasCpf":false,"role":"DEPENDENT","evaResult":"ACTIVATED_NO_CPF","eventId":"eva:pgtap:1:0:fa3"}]'::jsonb $$;
select is(
  gestor.record_telemedicine_life_results('00000000-0000-4000-8118-0000000000a1',
    '00000000-0000-4000-8118-000000000ea1', pg_temp.activated(), 'pgtap-118'),
  '{"updated": 3, "subscriptionStatus": "ACTIVE"}'::jsonb,
  'grava as três vidas e ativa a assinatura'
);
select is(
  (select string_agg(te.status || ':' || te.provider || ':' || te.external_id, ',' order by te.subscription_member_id)
   from gestor.telemedicine_enrollments te
   join gestor.subscription_members sm on sm.id = te.subscription_member_id
   where sm.subscription_id = '00000000-0000-4000-8118-000000000ea1'),
  'ACTIVE:EVA:sg-member:00000000-0000-4000-8118-000000000fa1,ACTIVE:EVA:sg-member:00000000-0000-4000-8118-000000000fa2,ACTIVE:EVA:sg-member:00000000-0000-4000-8118-000000000fa3',
  'vidas ativas pela EVA, com o id estável'
);
select is(
  (select first_access_url_ciphertext from gestor.telemedicine_enrollments
   where subscription_member_id = '00000000-0000-4000-8118-000000000fa1'),
  'v1.link-ficticio',
  'titular com link cifrado do portal do paciente'
);
select is(
  (select (provider_payload->>'hasCpf')::boolean from gestor.telemedicine_enrollments
   where subscription_member_id = '00000000-0000-4000-8118-000000000fa3'),
  false,
  'criança registrada sem CPF (sem acesso próprio)'
);
select is(
  (select o.status from gestor.orders o where o.id = '00000000-0000-4000-8118-000000000ba1'),
  'ACTIVE',
  'pedido fica ativo'
);
select is(
  (select count(*)::integer from gestor.telemedicine_provisioning_events
   where organization_id = '00000000-0000-4000-8118-0000000000a1' and event_type = 'EVA_LIFE_ACTIVATE'),
  3,
  'histórico de cada vida'
);
select lives_ok(
  $$select gestor.record_telemedicine_life_results('00000000-0000-4000-8118-0000000000a1',
      '00000000-0000-4000-8118-000000000ea1', pg_temp.activated(), 'pgtap-118')$$,
  'repetir o mesmo resultado não quebra'
);
select is(
  (select count(*)::integer from gestor.telemedicine_provisioning_events
   where organization_id = '00000000-0000-4000-8118-0000000000a1'),
  3,
  'repetir não duplica o histórico'
);
select ok(
  not exists (
    select 1 from gestor.telemedicine_enrollments te
    where te.organization_id = '00000000-0000-4000-8118-0000000000a1'
      and (te.provider_payload ? 'cpf' or te.provider_payload::text ~ '[0-9]{11}')
  ) and not exists (
    select 1 from gestor.telemedicine_provisioning_events e
    where e.organization_id = '00000000-0000-4000-8118-0000000000a1'
      and (e.request_payload ? 'cpf' or e.request_payload::text ~ '[0-9]{11}')
  ),
  'nenhum CPF gravado'
);

-- A mesma pessoa em outra assinatura de telemedicina da empresa: não ativa de novo.
select is(
  (select m->>'activeElsewhere'
   from jsonb_array_elements(gestor.telemedicine_life_snapshot('00000000-0000-4000-8118-0000000000a1',
          '00000000-0000-4000-8118-000000000ea3')->'members') m),
  'true',
  'titular já ativo em outro plano aparece como activeElsewhere'
);

-- ---------------------------------------------------------------------------
-- Um dependente sai e a suspensão por atraso (G15)
-- ---------------------------------------------------------------------------
reset role;
update gestor.telemedicine_life_jobs set status = 'DONE' where status = 'PROCESSING';
update gestor.subscription_members set status = 'CANCELLED'
where id = '00000000-0000-4000-8118-000000000fa2';
select is(
  (select trigger_source || ':' || trigger_event_type from gestor.telemedicine_life_jobs
   where subscription_id = '00000000-0000-4000-8118-000000000ea1' and status = 'PENDING'),
  'MEMBER:subscription_member.cancelled',
  'dependente que sai abre a conferência'
);
select pg_temp.outbox('00000000-0000-4000-8118-0000000000a1', 'telemedicine.subscription.suspended.v1', '00000000-0000-4000-8118-000000000ea1');
select is(pg_temp.open_jobs('00000000-0000-4000-8118-000000000ea1'), 1, 'suspensão por atraso junta na conferência aberta');

-- authenticated não enxerga a fila.
set local role authenticated;
select throws_ok(
  $$select count(*) from gestor.telemedicine_life_jobs$$, '42501', null, 'authenticated não lê a fila');
reset role;

select * from finish();
rollback;
