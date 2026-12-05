-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/102_luto_plan_sale.test.sql
begin;
select plan(58);

-- Frente L5: venda do plano funerário (pedido, contrato, assinatura,
-- beneficiários e carência) e primeira cobrança sem regra de divisão.
-- Todos os dados são fictícios. Os dias de carência abaixo (90 e 180) são só
-- para o teste; os valores reais dependem do cliente.

-- ---------------------------------------------------------------------------
-- Estrutura e privilégios
-- ---------------------------------------------------------------------------

select has_function('gestor', 'command_create_order', array['jsonb'], 'comando de venda existe');
select is_definer('gestor', 'command_create_order', array['jsonb'], 'comando de venda roda como SECURITY DEFINER');
select ok(
  (select 'search_path=""' = any(p.proconfig) from pg_proc p
   where p.oid = 'gestor.command_create_order(jsonb)'::regprocedure),
  'comando de venda fixa search_path vazio'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_create_order(jsonb)', 'execute'),
  'visitante (anon) não executa o comando de venda'
);
select ok(
  not has_function_privilege('authenticated', 'gestor.command_create_order(jsonb)', 'execute'),
  'usuário logado não chama o comando direto (o preço vem da plan-sale)'
);
select ok(
  has_function_privilege('service_role', 'gestor.command_create_order(jsonb)', 'execute'),
  'service_role (plan-sale) executa o comando de venda'
);
select ok(
  not has_function_privilege('anon', 'gestor.command_create_billing(jsonb)', 'execute')
  and has_function_privilege('authenticated', 'gestor.command_create_billing(jsonb)', 'execute')
  and has_function_privilege('service_role', 'gestor.command_create_billing(jsonb)', 'execute'),
  'cobrança mantém as permissões da 202610170005'
);
select ok(
  not has_function_privilege('anon', 'gestor_private.profile_has_permission(uuid,uuid,text)', 'execute')
  and not has_function_privilege('authenticated', 'gestor_private.profile_has_permission(uuid,uuid,text)', 'execute'),
  'checagem de permissão por perfil fica interna'
);

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS)
-- ---------------------------------------------------------------------------

insert into gestor.organizations (id, legal_name, trade_name, slug) values
  ('00000000-0000-4000-8000-0000000005a1', 'Funerária Teste A Ltda', 'Funerária Teste A', 'pgtap-luto-a'),
  ('00000000-0000-4000-8000-0000000005a2', 'Empresa Teste B Ltda', 'Empresa Teste B', 'pgtap-outra-b');

select gestor_private.apply_default_tenant_roles('00000000-0000-4000-8000-0000000005a1');
select gestor_private.apply_default_tenant_roles('00000000-0000-4000-8000-0000000005a2');
select gestor_private.apply_funeral_telemedicine_template('00000000-0000-4000-8000-0000000005a1');
select gestor_private.apply_funeral_telemedicine_template('00000000-0000-4000-8000-0000000005a2');

-- Carência fictícia só no catálogo da empresa A.
update gestor.product_versions pv set waiting_period_days = 90
from gestor.products p
where p.id = pv.product_id
  and p.organization_id = '00000000-0000-4000-8000-0000000005a1'
  and p.code = 'FUNERAL';
update gestor.product_version_benefits pvb set waiting_period_days = 180
from gestor.product_versions pv, gestor.products p, gestor.benefits b
where pvb.product_version_id = pv.id and p.id = pv.product_id and b.id = pvb.benefit_id
  and p.organization_id = '00000000-0000-4000-8000-0000000005a1'
  and p.code = 'FUNERAL' and b.code = 'CREMATION';

insert into auth.users (id, email) values
  ('00000000-0000-4000-8000-0000000005c1', 'vendedora.a@example.test'),
  ('00000000-0000-4000-8000-0000000005c2', 'financeiro.a@example.test'),
  ('00000000-0000-4000-8000-0000000005c9', 'vendedor.b@example.test');
insert into gestor.profiles (id, full_name) values
  ('00000000-0000-4000-8000-0000000005c1', 'Vendedora Teste A'),
  ('00000000-0000-4000-8000-0000000005c2', 'Financeiro Teste A'),
  ('00000000-0000-4000-8000-0000000005c9', 'Vendedor Teste B')
on conflict (id) do update set full_name = excluded.full_name;

insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('00000000-0000-4000-8000-0000000005e1', '00000000-0000-4000-8000-0000000005a1', '00000000-0000-4000-8000-0000000005c1'),
  ('00000000-0000-4000-8000-0000000005e2', '00000000-0000-4000-8000-0000000005a1', '00000000-0000-4000-8000-0000000005c2'),
  ('00000000-0000-4000-8000-0000000005e9', '00000000-0000-4000-8000-0000000005a2', '00000000-0000-4000-8000-0000000005c9')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('00000000-0000-4000-8000-0000000005e1'::uuid, '00000000-0000-4000-8000-0000000005a1'::uuid, 'SELLER'),
  ('00000000-0000-4000-8000-0000000005e2'::uuid, '00000000-0000-4000-8000-0000000005a1'::uuid, 'FINANCE'),
  ('00000000-0000-4000-8000-0000000005e9'::uuid, '00000000-0000-4000-8000-0000000005a2'::uuid, 'SELLER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

insert into gestor.people (id, organization_id, full_name, status) values
  -- Família A: titular e dois dependentes.
  ('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005a1', 'Ana Teste', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000005b2', '00000000-0000-4000-8000-0000000005a1', 'Bruno Teste', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000005b3', '00000000-0000-4000-8000-0000000005a1', 'Carla Teste', 'ACTIVE'),
  -- Pessoa da empresa A fora da família.
  ('00000000-0000-4000-8000-0000000005b4', '00000000-0000-4000-8000-0000000005a1', 'Diego Teste', 'ACTIVE'),
  -- Funcionários vendedores.
  ('00000000-0000-4000-8000-0000000005b5', '00000000-0000-4000-8000-0000000005a1', 'Vendedora Teste A', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000005b6', '00000000-0000-4000-8000-0000000005a1', 'Vendedor Suspenso A', 'ACTIVE'),
  ('00000000-0000-4000-8000-0000000005b8', '00000000-0000-4000-8000-0000000005a2', 'Vendedor Teste B', 'ACTIVE'),
  -- Família B.
  ('00000000-0000-4000-8000-0000000005b9', '00000000-0000-4000-8000-0000000005a2', 'Eva Teste', 'ACTIVE');

insert into gestor.households (id, organization_id, display_name, primary_person_id) values
  ('00000000-0000-4000-8000-0000000005f1', '00000000-0000-4000-8000-0000000005a1', 'Família Teste A', '00000000-0000-4000-8000-0000000005b1'),
  ('00000000-0000-4000-8000-0000000005f9', '00000000-0000-4000-8000-0000000005a2', 'Família Teste B', '00000000-0000-4000-8000-0000000005b9');
insert into gestor.household_members (household_id, person_id, relationship, is_primary) values
  ('00000000-0000-4000-8000-0000000005f1', '00000000-0000-4000-8000-0000000005b1', 'TITULAR', true),
  ('00000000-0000-4000-8000-0000000005f1', '00000000-0000-4000-8000-0000000005b2', 'FILHO', false),
  ('00000000-0000-4000-8000-0000000005f1', '00000000-0000-4000-8000-0000000005b3', 'CONJUGE', false),
  ('00000000-0000-4000-8000-0000000005f9', '00000000-0000-4000-8000-0000000005b9', 'TITULAR', true);

insert into gestor.customer_accounts (organization_id, account_kind, household_id, display_name) values
  ('00000000-0000-4000-8000-0000000005a1', 'HOUSEHOLD', '00000000-0000-4000-8000-0000000005f1', 'Família Teste A');

insert into gestor.employees (id, organization_id, membership_id, person_id) values
  ('00000000-0000-4000-8000-0000000005d1', '00000000-0000-4000-8000-0000000005a1', '00000000-0000-4000-8000-0000000005e1', '00000000-0000-4000-8000-0000000005b5'),
  ('00000000-0000-4000-8000-0000000005d2', '00000000-0000-4000-8000-0000000005a1', null, '00000000-0000-4000-8000-0000000005b6'),
  ('00000000-0000-4000-8000-0000000005d9', '00000000-0000-4000-8000-0000000005a2', '00000000-0000-4000-8000-0000000005e9', '00000000-0000-4000-8000-0000000005b8');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status) values
  ('00000000-0000-4000-8000-000000000561', '00000000-0000-4000-8000-0000000005a1', '00000000-0000-4000-8000-0000000005d1', 'PGTAP-A1', 'ACTIVE'),
  ('00000000-0000-4000-8000-000000000562', '00000000-0000-4000-8000-0000000005a1', '00000000-0000-4000-8000-0000000005d2', 'PGTAP-A2', 'SUSPENDED'),
  ('00000000-0000-4000-8000-000000000569', '00000000-0000-4000-8000-0000000005a2', '00000000-0000-4000-8000-0000000005d9', 'PGTAP-B1', 'ACTIVE');

-- Item de pedido com os ids do catálogo da empresa (preço já calculado, como
-- faz a plan-sale com packages/domain).
create function pg_temp.item(p_org uuid, p_code text, p_first bigint, p_recurring bigint, p_members jsonb)
returns jsonb language sql as $$
  select jsonb_build_object(
    'productId', p.id,
    'productVersionId', pv.id,
    'pricingRuleId', pr.id,
    'productCode', p.product_type,
    'firstCycleCents', p_first::text,
    'recurringCents', p_recurring::text,
    'pricingSnapshot', jsonb_build_object('engineVersion', '1.0', 'test', true),
    'members', p_members
  )
  from gestor.products p
  join gestor.product_versions pv on pv.product_id = p.id and pv.version = 1
  join gestor.pricing_rules pr on pr.product_version_id = pv.id and pr.version = 1
  where p.organization_id = p_org and p.code = p_code
$$;

create function pg_temp.offer(p_org uuid, p_code text) returns uuid language sql as $$
  select o.id from gestor.offers o where o.organization_id = p_org and o.code = p_code
$$;

create function pg_temp.members(variadic p_people uuid[]) returns jsonb language sql as $$
  select coalesce(jsonb_agg(jsonb_build_object('personId', x) order by o), '[]'::jsonb)
  from unnest(p_people) with ordinality as u(x, o)
$$;

create function pg_temp.sale(
  p_org uuid, p_actor uuid, p_household uuid, p_offer uuid, p_seller uuid,
  p_billing_day integer, p_items jsonb, p_key text
) returns jsonb language sql as $$
  select jsonb_build_object(
    'organizationId', p_org,
    'actorProfileId', p_actor,
    'householdId', p_household,
    'offerId', p_offer,
    'sellerId', p_seller,
    'billingDay', p_billing_day,
    'source', 'MANUAL',
    'idempotencyKey', p_key,
    'requestId', 'pgtap-request',
    'pricingSnapshot', jsonb_build_object('engineVersion', '1.0', 'test', true),
    'totalFirstCycleCents', (select sum((i->>'firstCycleCents')::bigint) from jsonb_array_elements(p_items) i)::text,
    'recurringTotalCents', (select sum((i->>'recurringCents')::bigint) from jsonb_array_elements(p_items) i)::text,
    'items', p_items
  )
$$;

create temp table t_result (k text primary key, v jsonb);
grant all on t_result to public;

-- Data da venda no fuso da empresa (America/Sao_Paulo por padrão).
create function pg_temp.today() returns date language sql as $$
  select (timezone('America/Sao_Paulo', now()))::date
$$;

-- ---------------------------------------------------------------------------
-- Venda pela plan-sale (service_role + usuário do JWT em actorProfileId)
-- ---------------------------------------------------------------------------

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select lives_ok(
  $$insert into t_result values ('combo', gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'COMBO'),
      null,
      10,
      jsonb_build_array(
        pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500,
          pg_temp.members('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005b2', '00000000-0000-4000-8000-0000000005b3')),
        pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'TELEMEDICINE', 7980, 7980,
          pg_temp.members('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005b2'))
      ),
      'pgtap-venda-combo-0001')))$$,
  'vendedora da empresa A vende o combo para a própria família'
);

reset role;

select is(
  (select row(o.status, o.seller_id, o.total_first_cycle_cents, o.recurring_total_cents)::text
   from gestor.orders o where o.id = (select (v->>'id')::uuid from t_result where k = 'combo')),
  '(AWAITING_SIGNATURE,00000000-0000-4000-8000-000000000561,24480,9480)',
  'pedido aguarda assinatura, com o vendedor do próprio usuário e o preço recebido'
);
select is(
  (select string_agg(c.contract_type || ':' || c.status, ',' order by c.contract_type)
   from gestor.contracts c where c.order_id = (select (v->>'id')::uuid from t_result where k = 'combo')),
  'FUNERAL:AWAITING_SIGNATURE,TELEMEDICINE:AWAITING_SIGNATURE',
  'um contrato por produto, aguardando assinatura'
);
select is(
  (select string_agg(s.product_code || ':' || s.status || ':' || s.billing_day, ',' order by s.product_code)
   from gestor.subscriptions s
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo')),
  'FUNERAL:PENDING_SIGNATURE:10,TELEMEDICINE:PENDING_SIGNATURE:10',
  'uma assinatura por produto, com o dia de vencimento'
);
select is(
  (select s.waiting_period_ends_at from gestor.subscriptions s
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and s.product_code = 'FUNERAL'),
  pg_temp.today() + 90,
  'assinatura funerária grava o fim da carência do catálogo'
);
select is(
  (select s.waiting_period_ends_at from gestor.subscriptions s
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and s.product_code = 'TELEMEDICINE'),
  pg_temp.today(),
  'telemedicina sem carência termina a carência na data da venda'
);
select is(
  (select s.snapshot #>> '{waitingPeriod,basis}' from gestor.subscriptions s
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and s.product_code = 'FUNERAL'),
  'SALE_DATE',
  'snapshot da assinatura registra a base da carência'
);
select is(
  (select string_agg(sm.role || ':' || sm.status || ':' || sm.relationship, ',' order by sm.role, sm.relationship)
   from gestor.subscription_members sm
   join gestor.subscriptions s on s.id = sm.subscription_id
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and s.product_code = 'FUNERAL'),
  'DEPENDENT:PENDING:CONJUGE,DEPENDENT:PENDING:FILHO,PRIMARY_HOLDER:PENDING:TITULAR',
  'beneficiários do plano funerário: titular e dois dependentes'
);
select is(
  (select count(*)::integer from gestor.subscription_members sm
   join gestor.subscriptions s on s.id = sm.subscription_id
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo')
     and s.product_code = 'FUNERAL'
     and sm.waiting_period_ends_at = pg_temp.today() + 90
     and sm.billable),
  3,
  'cada beneficiário funerário tem o fim da carência e é cobrável'
);
select is(
  (select string_agg(sm.person_id::text, ',' order by sm.person_id)
   from gestor.subscription_members sm
   join gestor.subscriptions s on s.id = sm.subscription_id
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and s.product_code = 'TELEMEDICINE'),
  '00000000-0000-4000-8000-0000000005b1,00000000-0000-4000-8000-0000000005b2',
  'telemedicina só para as vidas escolhidas (titular e um dependente)'
);
select is(
  (select count(*)::integer from gestor.funeral_coverages fc
   join gestor.subscriptions s on s.id = fc.subscription_id
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo')),
  6,
  'coberturas do plano funerário criadas a partir do catálogo'
);
select is(
  (select string_agg(b.code::text || ':' || (fc.waiting_period_ends_at - pg_temp.today()), ',' order by b.code::text)
   from gestor.funeral_coverages fc
   join gestor.benefits b on b.id = fc.benefit_id
   join gestor.subscriptions s on s.id = fc.subscription_id
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'combo')),
  'BURIAL:90,CREMATION:180,FUNERAL_ASSISTANCE:90,OSSUARY:90,PEDRO_FUSS:90,TRANSFER:90',
  'carência por cobertura: própria do benefício ou a do plano'
);
select is(
  (select string_agg(cp.role, ',' order by cp.role)
   from gestor.contract_parties cp
   join gestor.contracts c on c.id = cp.contract_id
   where c.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and c.contract_type = 'FUNERAL'),
  'CONTRACTING_PARTY,DEPENDENT,DEPENDENT,PRIMARY_HOLDER',
  'partes do contrato funerário: contratante, titular e dependentes'
);
select is(
  (select string_agg(cp.role, ',' order by cp.role)
   from gestor.contract_parties cp
   join gestor.contracts c on c.id = cp.contract_id
   where c.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and c.contract_type = 'TELEMEDICINE'),
  'CONTRACTING_PARTY,TELEMEDICINE_BENEFICIARY,TELEMEDICINE_BENEFICIARY',
  'partes do contrato de telemedicina: contratante e beneficiários'
);
select is(
  (select jsonb_array_length(c.coverage_snapshot->'benefits') from gestor.contracts c
   where c.order_id = (select (v->>'id')::uuid from t_result where k = 'combo') and c.contract_type = 'FUNERAL'),
  6,
  'contrato guarda as coberturas e carências vendidas'
);
select is(
  (select contract_status from gestor.customer_accounts
   where household_id = '00000000-0000-4000-8000-0000000005f1'),
  'PENDING_SIGNATURE',
  'cliente passa a aguardar assinatura no Customer 360'
);
select is(
  (select actor_profile_id from gestor.audit_logs
   where source = 'PLAN_SALE' and record_id = (select v->>'id' from t_result where k = 'combo')),
  '00000000-0000-4000-8000-0000000005c1'::uuid,
  'auditoria registra quem vendeu'
);
select is(
  (select jsonb_array_length(v->'subscriptions') from t_result where k = 'combo'),
  2,
  'resposta traz as assinaturas criadas'
);

-- Repetição da mesma venda devolve o mesmo pedido.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select lives_ok(
  $$insert into t_result values ('combo-repeat', gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'COMBO'),
      null,
      10,
      jsonb_build_array(
        pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500,
          pg_temp.members('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005b2', '00000000-0000-4000-8000-0000000005b3')),
        pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'TELEMEDICINE', 7980, 7980,
          pg_temp.members('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005b2'))
      ),
      'pgtap-venda-combo-0001')))$$,
  'repetir a venda com a mesma chave não falha'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null,
      10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-venda-combo-0001'))$$,
  '22023', 'Chave de idempotência já usada em outra venda.',
  'mesma chave com outra venda é recusada'
);
reset role;

select is(
  (select row((a.v->>'id') = (b.v->>'id'), b.v->>'duplicate')::text
   from t_result a, t_result b where a.k = 'combo' and b.k = 'combo-repeat'),
  '(t,true)',
  'repetição devolve o mesmo pedido marcado como duplicado'
);
select is(
  (select count(*)::integer from gestor.orders where household_id = '00000000-0000-4000-8000-0000000005f1'),
  1,
  'só um pedido foi criado para a família'
);

-- ---------------------------------------------------------------------------
-- Outra empresa não vende com família, oferta, vendedor ou catálogo da Luto
-- ---------------------------------------------------------------------------

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c9',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-cross-actor-01'))$$,
  '42501', 'Sales permission required',
  'usuário da empresa B não vende na empresa A'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c2',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-no-permission-01'))$$,
  '42501', 'Sales permission required',
  'membro da empresa A sem sales.write não vende'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a2',
      '00000000-0000-4000-8000-0000000005c9',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a2', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a2', 'FUNERAL', 16500, 1500, null)),
      'pgtap-cross-household'))$$,
  '22023', 'Família não encontrada nesta empresa.',
  'empresa B não vende para a família da empresa A'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a2',
      '00000000-0000-4000-8000-0000000005c9',
      '00000000-0000-4000-8000-0000000005f9',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a2', 'FUNERAL', 16500, 1500, null)),
      'pgtap-cross-offer-01'))$$,
  '22023', 'Oferta não encontrada ou inativa nesta empresa.',
  'empresa B não usa a oferta da empresa A'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a2',
      '00000000-0000-4000-8000-0000000005c9',
      '00000000-0000-4000-8000-0000000005f9',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a2', 'FUNERAL_ONLY'),
      '00000000-0000-4000-8000-000000000561', 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a2', 'FUNERAL', 16500, 1500, null)),
      'pgtap-cross-seller-01'))$$,
  '22023', 'Vendedor inválido para esta empresa.',
  'empresa B não usa o vendedor da empresa A'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a2',
      '00000000-0000-4000-8000-0000000005c9',
      '00000000-0000-4000-8000-0000000005f9',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a2', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-cross-catalog'))$$,
  '22023', 'Item não pertence à oferta desta empresa.',
  'empresa B não usa produto e preço da empresa A'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500,
        pg_temp.members('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005b9'))),
      'pgtap-cross-person'))$$,
  '22023', 'Pessoa não pertence a esta família.',
  'pessoa da empresa B não entra como beneficiária na empresa A'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500,
        pg_temp.members('00000000-0000-4000-8000-0000000005b4'))),
      'pgtap-other-family'))$$,
  '22023', 'Pessoa não pertence a esta família.',
  'pessoa de fora da família não vira beneficiária'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      '00000000-0000-4000-8000-000000000562', 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-suspended-seller'))$$,
  '22023', 'Vendedor inválido para esta empresa.',
  'vendedor suspenso não vende'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'TELEMEDICINE_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-wrong-offer-item'))$$,
  '22023', 'Item não pertence à oferta desta empresa.',
  'produto fora da oferta escolhida é recusado'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 31,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null)),
      'pgtap-billing-day-31'))$$,
  '22023', 'Dia de vencimento deve ser entre 1 e 28.',
  'dia de vencimento fora de 1 a 28 é recusado'
);
select throws_ok(
  $$select gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a1',
      '00000000-0000-4000-8000-0000000005c1',
      '00000000-0000-4000-8000-0000000005f1',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      null, 10,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500,
        pg_temp.members('00000000-0000-4000-8000-0000000005b1', '00000000-0000-4000-8000-0000000005b1'))),
      'pgtap-repeated-person'))$$,
  '22023', 'Pessoa repetida no mesmo produto.',
  'mesma pessoa duas vezes no produto é recusada'
);

-- Controle: a empresa B vende normalmente com os próprios dados.
select lives_ok(
  $$insert into t_result values ('b-own', gestor.command_create_order(pg_temp.sale(
      '00000000-0000-4000-8000-0000000005a2',
      '00000000-0000-4000-8000-0000000005c9',
      '00000000-0000-4000-8000-0000000005f9',
      pg_temp.offer('00000000-0000-4000-8000-0000000005a2', 'FUNERAL_ONLY'),
      null, 5,
      jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a2', 'FUNERAL', 5500, 500, null)),
      'pgtap-b-own-sale')))$$,
  'empresa B vende com a própria família, oferta e vendedor'
);

-- Chamada de sistema (worker, sem usuário): compatível com a versão anterior.
select lives_ok(
  $$insert into t_result values ('system', gestor.command_create_order(jsonb_build_object(
      'organizationId', '00000000-0000-4000-8000-0000000005a1',
      'householdId', '00000000-0000-4000-8000-0000000005f1',
      'offerId', pg_temp.offer('00000000-0000-4000-8000-0000000005a1', 'FUNERAL_ONLY'),
      'source', 'MANUAL',
      'pricingSnapshot', '{}'::jsonb,
      'totalFirstCycleCents', '16500',
      'recurringTotalCents', '1500',
      'items', jsonb_build_array(pg_temp.item('00000000-0000-4000-8000-0000000005a1', 'FUNERAL', 16500, 1500, null))
  )))$$,
  'chamada de sistema sem lista de pessoas continua funcionando'
);
reset role;

select is(
  (select count(*)::integer from gestor.orders where organization_id = '00000000-0000-4000-8000-0000000005a2'),
  1,
  'tentativas recusadas não deixaram pedido na empresa B'
);
select is(
  (select row(o.seller_id, (select count(*) from gestor.orders x where x.organization_id = '00000000-0000-4000-8000-0000000005a1'))::text
   from gestor.orders o where o.id = (select (v->>'id')::uuid from t_result where k = 'b-own')),
  '(00000000-0000-4000-8000-000000000569,2)',
  'venda da empresa B fica com o vendedor B; empresa A tem só as vendas válidas'
);
select is(
  (select count(*)::integer from gestor.subscription_members sm
   join gestor.subscriptions s on s.id = sm.subscription_id
   join gestor.order_items oi on oi.id = s.order_item_id
   where oi.order_id = (select (v->>'id')::uuid from t_result where k = 'system')),
  3,
  'sem lista de pessoas a família inteira vira beneficiária'
);
select is(
  (select seller_id from gestor.orders where id = (select (v->>'id')::uuid from t_result where k = 'system')),
  null::uuid,
  'chamada de sistema sem vendedor não inventa vendedor'
);

-- Usuário logado e visitante não chamam o comando direto.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000005c1","role":"authenticated"}', true);
select throws_ok(
  $$select gestor.command_create_order('{"organizationId":"00000000-0000-4000-8000-0000000005a1"}'::jsonb)$$,
  '42501', null,
  'vendedora logada não chama o comando direto pelo navegador'
);
reset role;
set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select throws_ok(
  $$select gestor.command_create_order('{"organizationId":"00000000-0000-4000-8000-0000000005a1"}'::jsonb)$$,
  '42501', null,
  'visitante não chama o comando de venda'
);
reset role;

-- ---------------------------------------------------------------------------
-- Primeira cobrança: sem regra de divisão a cobrança é criada
-- ---------------------------------------------------------------------------

create function pg_temp.billing(p_key text, p_allocations jsonb) returns jsonb language sql as $$
  select jsonb_build_object(
    'organizationId', '00000000-0000-4000-8000-0000000005a1',
    'orderId', (select v->>'id' from t_result where k = 'combo'),
    'householdId', '00000000-0000-4000-8000-0000000005f1',
    'dueDate', (current_date + 5)::text,
    'method', 'PIX',
    'idempotencyKey', p_key,
    'quote', jsonb_build_object(
      'grandFirstCycleCents', '24480',
      'discountTotalCents', '0',
      'lines', jsonb_build_array(
        jsonb_build_object('componentCode', 'FUNERAL_ADHESION', 'productCode', 'FUNERAL', 'label', 'Adesão',
          'quantity', 3, 'unitAmountCents', '50000', 'totalAmountCents', '150000', 'cadence', 'INSTALLMENT', 'installments', 10),
        jsonb_build_object('componentCode', 'FUNERAL_MAINTENANCE', 'productCode', 'FUNERAL', 'label', 'Manutenção',
          'quantity', 1, 'unitAmountCents', '1500', 'totalAmountCents', '1500', 'cadence', 'RECURRING', 'installments', 1),
        jsonb_build_object('componentCode', 'TELEMEDICINE_MONTHLY', 'productCode', 'TELEMEDICINE', 'label', 'Telemedicina',
          'quantity', 2, 'unitAmountCents', '3990', 'totalAmountCents', '7980', 'cadence', 'RECURRING', 'installments', 1)
      )
    ),
    'allocations', p_allocations
  )
$$;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select lives_ok(
  $$insert into t_result values ('billing-no-split', gestor.command_create_billing(pg_temp.billing(
      'pgtap-charge-no-split',
      jsonb_build_array(
        jsonb_build_object('productCode', 'FUNERAL', 'recipientCode', 'LUTO', 'amountCents', '16500', 'ruleVersion', 1),
        jsonb_build_object('productCode', 'TELEMEDICINE', 'recipientCode', 'EVA', 'amountCents', '7980', 'ruleVersion', 1)
      ))))$$,
  'sem regra de divisão a primeira cobrança é criada'
);
reset role;

select is(
  (select row(c.status, c.amount_cents, c.provider, i.status, i.total_cents)::text
   from gestor.charges c join gestor.invoices i on i.id = c.invoice_id
   where c.id = (select (v->>'chargeId')::uuid from t_result where k = 'billing-no-split')),
  '(CREATED,24480,MANUAL,OPEN,24480)',
  'fatura e cobrança criadas com o valor total (gateway inalterado)'
);
select is(
  (select count(*)::integer from gestor.charge_split_allocations
   where charge_id = (select (v->>'chargeId')::uuid from t_result where k = 'billing-no-split')),
  0,
  'sem regra não há divisão automática'
);
select is(
  (select jsonb_array_length(v->'splitAllocationsSkipped') from t_result where k = 'billing-no-split'),
  2,
  'resposta informa as divisões ignoradas por falta de regra'
);

-- Com regra ativa para o funeral, a divisão do funeral continua sendo gravada.
insert into gestor.split_rules (id, organization_id, code, product_code, version, effective_from, status) values
  ('00000000-0000-4000-8000-000000000571', '00000000-0000-4000-8000-0000000005a1', 'PGTAP_FUNERAL', 'FUNERAL', 1, current_date - 1, 'ACTIVE');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select lives_ok(
  $$insert into t_result values ('billing-with-rule', gestor.command_create_billing(pg_temp.billing(
      'pgtap-charge-with-rule',
      jsonb_build_array(
        jsonb_build_object('productCode', 'FUNERAL', 'recipientCode', 'LUTO', 'amountCents', '16500', 'ruleVersion', 1),
        jsonb_build_object('productCode', 'TELEMEDICINE', 'recipientCode', 'EVA', 'amountCents', '7980', 'ruleVersion', 1)
      ))))$$,
  'cobrança com regra de divisão do funeral é criada'
);
select throws_ok(
  $$select gestor.command_create_billing(pg_temp.billing(
      'pgtap-charge-wrong-version',
      jsonb_build_array(
        jsonb_build_object('productCode', 'FUNERAL', 'recipientCode', 'LUTO', 'amountCents', '16500', 'ruleVersion', 2)
      )))$$,
  'Active split rule not found for product FUNERAL version 2',
  'com regra ativa, versão errada da regra continua bloqueando'
);
reset role;

select is(
  (select string_agg(a.product_code || ':' || a.recipient_code || ':' || a.amount_cents || ':' || a.split_rule_id, ',')
   from gestor.charge_split_allocations a
   where a.charge_id = (select (v->>'chargeId')::uuid from t_result where k = 'billing-with-rule')),
  'FUNERAL:LUTO:16500:00000000-0000-4000-8000-000000000571',
  'divisão do produto com regra é gravada como antes'
);
select is(
  (select v->'splitAllocationsSkipped'->0->>'productCode' from t_result where k = 'billing-with-rule'),
  'TELEMEDICINE',
  'produto sem regra fica sem divisão na mesma cobrança'
);

select * from finish();
rollback;
