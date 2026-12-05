-- Trem V1 "Eva Vende" / E1: banco do modo vendedor (20261111000000_eva_vender_v1.sql).
-- Cobre: flag eva.vender_v1 nasce desligada; planos por produto (flag desligada devolve
-- enabled=false); criar por produto (funil do produto, produto sem funil = erro claro, origem pap
-- grava field_sale, chamada antiga de 5 argumentos igual); fila de pós-venda isolada por vendedor;
-- anon não executa. Tudo sintético e revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(29);

-- 01 Diretoria · 02 supervisora A · 03 vendedor A · 04 supervisor B · 05 vendedor B · 06 de fora
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('e1a00000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'e1a0-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 6) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('e1a00000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Vend A','Sup B','Vend B','Vend fora'])[n],
  'e1a0-user-' || n || '@example.test', true
from generate_series(1, 6) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('e1a00000-0000-0000-0000-000000000010', 'E1A Franquias', 'e1a-franquias', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'e1a00000-0000-0000-0000-000000000010', ('e1a00000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 5) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('e1a00000-0000-0000-0000-000000000001', 'c_level'),
  ('e1a00000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('e1a00000-0000-0000-0000-000000000003', 'seller'),
  ('e1a00000-0000-0000-0000-000000000004', 'franchise_manager'),
  ('e1a00000-0000-0000-0000-000000000005', 'seller'),
  ('e1a00000-0000-0000-0000-000000000006', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'e1a00000-0000-0000-0000-000000000001', true, 'e1a00000-0000-0000-0000-000000000001', 'e1a0 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

-- Funil MobiMedical sem product_key (prova a busca antiga) e funil Freemobi com product_key.
-- Não existe funil MOBIPEDIDOS nesta empresa: serve para provar o erro claro.
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('e1a00000-0000-0000-0000-000000000301', 'E1A funil mobimedical', 'e1a00000-0000-0000-0000-000000000001', 0,
  'e1a00000-0000-0000-0000-000000000010');
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key)
values ('e1a00000-0000-0000-0000-000000000311', 'E1A funil freemobi', 'e1a00000-0000-0000-0000-000000000001', 1,
  'e1a00000-0000-0000-0000-000000000010', 'FREEMOBI');
select set_config('eva.funil_sync', 'on', true);
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id, funnel_key, funnel_block, funnel_mode) values
  ('e1a00000-0000-0000-0000-000000000302', 'e1a00000-0000-0000-0000-000000000301', 'Novo lead', 0, 'slate',
   'e1a00000-0000-0000-0000-000000000010', 'NOVO_LEAD', 'VENDA', 'LIVRE'),
  ('e1a00000-0000-0000-0000-000000000303', 'e1a00000-0000-0000-0000-000000000301', 'Em contato', 1, 'slate',
   'e1a00000-0000-0000-0000-000000000010', 'EM_CONTATO', 'VENDA', 'LIVRE'),
  ('e1a00000-0000-0000-0000-000000000304', 'e1a00000-0000-0000-0000-000000000301', 'Degustação realizada', 2, 'slate',
   'e1a00000-0000-0000-0000-000000000010', 'DEGUSTACAO_REALIZADA', 'VENDA', 'LIVRE'),
  ('e1a00000-0000-0000-0000-000000000312', 'e1a00000-0000-0000-0000-000000000311', 'Em contato', 0, 'slate',
   'e1a00000-0000-0000-0000-000000000010', 'EM_CONTATO', 'VENDA', 'LIVRE');
select set_config('eva.funil_sync', '', true);
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
select p, ('e1a00000-0000-0000-0000-00000000000' || n)::uuid, n, 'e1a00000-0000-0000-0000-000000000010'
from unnest(array['e1a00000-0000-0000-0000-000000000301'::uuid, 'e1a00000-0000-0000-0000-000000000311'::uuid]) p,
     unnest(array[3, 5]) n;

-- Duas franquias, cada uma com seu vendedor (mesmo arranjo do teste F50N).
select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select set_config('e1a0.a', (public.eva_revenda_create('e1a00000-0000-0000-0000-000000000010', 'Franquia A', 'E1A-A',
  'e1a00000-0000-0000-0000-000000000002', 'e1a0 franquia A', 'e1a0-create-a-01')->>'businessUnitId'), true);
select set_config('e1a0.b', (public.eva_revenda_create('e1a00000-0000-0000-0000-000000000010', 'Franquia B', 'E1A-B',
  'e1a00000-0000-0000-0000-000000000004', 'e1a0 franquia B', 'e1a0-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('e1a00000-0000-0000-0000-000000000010', current_setting('e1a0.a')::uuid,
  'e1a00000-0000-0000-0000-000000000003', true, 'CLT', 'vendedor A entra', 'e1a0-team-a-03');
select public.eva_revenda_team_member_set('e1a00000-0000-0000-0000-000000000010', current_setting('e1a0.b')::uuid,
  'e1a00000-0000-0000-0000-000000000005', true, 'CLT', 'vendedor B entra', 'e1a0-team-b-05');

-- 1. Flag nasce desligada; anon não executa nenhuma RPC nova; as INVOKER são INVOKER.
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.vender_v1'),
  false, 'a flag eva.vender_v1 nasce desligada');
select ok(not has_function_privilege('anon', 'public.eva_product_plans_list(uuid)', 'execute')
    and not has_function_privilege('anon', 'public.eva_seller_postsale_queue(uuid,integer)', 'execute')
    and not has_function_privilege('anon', 'public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text)', 'execute')
    and not has_function_privilege('anon', 'public.eva_vendedor_venda_checar_produto(uuid,text,text,text,text)', 'execute')
    and not has_function_privilege('anon', 'public.eva_vender_v1_enabled(uuid)', 'execute'),
  'anon não executa as RPCs novas');
select ok(has_function_privilege('authenticated', 'public.eva_product_plans_list(uuid)', 'execute')
    and has_function_privilege('authenticated', 'public.eva_seller_postsale_queue(uuid,integer)', 'execute')
    and has_function_privilege('authenticated', 'public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text)', 'execute'),
  'quem entrou executa as RPCs novas');
select ok((select not prosecdef from pg_proc where oid = 'public.eva_product_plans_list(uuid)'::regprocedure)
    and (select prosecdef and proconfig::text like '%search_path%' from pg_proc
         where oid = 'public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text)'::regprocedure),
  'planos são SECURITY INVOKER; criar por produto é DEFINER com search_path fixo (prova de origem, 20261113000000)');
select ok((select prosecdef and proconfig::text like '%search_path%' from pg_proc
    where oid = 'public.eva_seller_postsale_queue(uuid,integer)'::regprocedure),
  'a fila de pós-venda é DEFINER com search_path vazio (finance e retenção não têm policy para o navegador)');

-- 2. Planos por produto.
insert into public.eva_products(id, code, name, status, sales_enabled) values
  ('e1a00000-0000-0000-0000-000000000501', 'E1A_VENDA', 'E1A com venda', 'active', true),
  ('e1a00000-0000-0000-0000-000000000502', 'E1A_SEM_VENDA', 'E1A sem venda', 'active', false);
insert into public.eva_product_plans(product_id, code, name, status, billing_interval, price_cents, setup_fee_cents,
  fidelity_months, sort_order) values
  ('e1a00000-0000-0000-0000-000000000501', 'MENSAL', 'Mensal', 'approved', 'monthly', 9900, 0, 0, 1),
  ('e1a00000-0000-0000-0000-000000000501', 'ANUAL', 'Anual', 'approved', 'annual', 120000, 0, 0, 2),
  ('e1a00000-0000-0000-0000-000000000502', 'FECHADO', 'Fechado', 'approved', 'monthly', 5000, 0, 0, 1);
insert into public.eva_product_plans(product_id, code, name, status) values
  ('e1a00000-0000-0000-0000-000000000501', 'RASCUNHO', 'Rascunho', 'draft');

select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_product_plans_list('e1a00000-0000-0000-0000-000000000010'), '{"enabled":false,"items":[]}'::jsonb,
  'flag desligada: planos devolvem enabled=false e nenhum item');
select is(public.eva_seller_postsale_queue('e1a00000-0000-0000-0000-000000000010'), '{"enabled":false,"items":[]}'::jsonb,
  'flag desligada: pós-venda devolve enabled=false e nenhum item');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('e1a00000-0000-0000-0000-000000000010', 'eva.vender_v1', true),
  ('e1a00000-0000-0000-0000-000000000010', 'eva.vendedor_nova_venda', true);

set local role authenticated;
select set_config('e1a0.plans', public.eva_product_plans_list('e1a00000-0000-0000-0000-000000000010')::text, true);
reset role;
select is(current_setting('e1a0.plans')::jsonb->>'enabled', 'true', 'flag ligada: planos habilitados');
select is((select jsonb_agg(i->>'planCode' order by i->>'planCode')
    from jsonb_array_elements(current_setting('e1a0.plans')::jsonb->'items') i
    where i->>'productCode' like 'E1A\_%'),
  '["ANUAL","MENSAL"]'::jsonb, 'só planos aprovados de produto com venda ligada (sem rascunho, sem produto fechado)');
select is((select (i->>'monthlyCents')::integer from jsonb_array_elements(current_setting('e1a0.plans')::jsonb->'items') i
    where i->>'planCode' = 'ANUAL' and i->>'productCode' = 'E1A_VENDA'),
  10000, 'plano anual volta com o valor mensal equivalente');
select ok((select bool_and(jsonb_typeof(i->'monthlyCents') = 'number' and i ? 'billingInterval' and i ? 'label' and i ? 'status')
    from jsonb_array_elements(current_setting('e1a0.plans')::jsonb->'items') i),
  'cada item traz os campos do contrato (monthlyCents, billingInterval, label, status)');

select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_product_plans_list('e1a00000-0000-0000-0000-000000000010')$$,
  '42501', null, 'quem não é da empresa não lê os planos');
reset role;

-- V1.3: origem pap exige o modo Campo ligado e o vendedor com perfil de campo.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('e1a00000-0000-0000-0000-000000000010', 'eva.vender_campo', true)
on conflict (empresa_id, flag_key) do update set enabled = true;
insert into private.eva_sales_seller_profiles (empresa_id, seller_user_id, employment_type, active, work_mode)
values ('e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000003', 'CLT', true, 'field')
on conflict (empresa_id, seller_user_id) do update set active = true, work_mode = 'field';

-- 3. Nova venda por produto.
select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
-- chamada antiga (5 argumentos) segue igual: funil MobiMedical achado pela busca antiga.
select set_config('e1a0.old', public.eva_vendedor_venda_criar('e1a00000-0000-0000-0000-000000000010', 'Cliente Antigo',
  '(41) 98888-1001', null, 'obs')::text, true);
reset role;
select is(current_setting('e1a0.old')::jsonb->>'status', 'criado', 'chamada antiga de 5 argumentos continua criando');
select is((select stage_id from public.crm_leads where id = (current_setting('e1a0.old')::jsonb->>'leadId')::uuid),
  'e1a00000-0000-0000-0000-000000000303'::uuid, 'chamada antiga: etapa Em contato do funil MobiMedical');
select ok(not (current_setting('e1a0.old')::jsonb ? 'productCode'), 'chamada antiga: retorno sem campo novo');

set local role authenticated;
-- chamada nova, MOBIMEDICAL explícito, mesmo resultado do funil.
select set_config('e1a0.mm', public.eva_vendedor_venda_criar('e1a00000-0000-0000-0000-000000000010', 'Cliente MM',
  '(41) 98888-1002', null, null, 'MOBIMEDICAL')::text, true);
-- FREEMOBI vai para o funil do produto.
select set_config('e1a0.fm', public.eva_vendedor_venda_criar('e1a00000-0000-0000-0000-000000000010', 'Cliente FM',
  '(41) 98888-1003', null, null, 'FREEMOBI')::text, true);
-- origem pap grava field_sale.
select set_config('e1a0.pap', public.eva_vendedor_venda_criar('e1a00000-0000-0000-0000-000000000010', 'Cliente PAP',
  '(41) 98888-1004', null, null, 'FREEMOBI', 'pap')::text, true);
reset role;
select is((select stage_id from public.crm_leads where id = (current_setting('e1a0.mm')::jsonb->>'leadId')::uuid),
  'e1a00000-0000-0000-0000-000000000303'::uuid, 'MOBIMEDICAL explícito cai no funil MobiMedical');
select is((select pipeline_id from public.crm_leads where id = (current_setting('e1a0.fm')::jsonb->>'leadId')::uuid),
  'e1a00000-0000-0000-0000-000000000311'::uuid, 'FREEMOBI cria o lead no funil do produto (pipelines.product_key)');
select is((select assigned_seller_id from public.crm_leads where id = (current_setting('e1a0.fm')::jsonb->>'leadId')::uuid),
  'e1a00000-0000-0000-0000-000000000003'::uuid, 'o lead nasce atribuído a quem criou');
select is((select routing_source from public.crm_leads where id = (current_setting('e1a0.pap')::jsonb->>'leadId')::uuid),
  'field_sale', 'origem pap grava routing_source = field_sale');
select ok((select routing_source is distinct from 'field_sale' from public.crm_leads
    where id = (current_setting('e1a0.fm')::jsonb->>'leadId')::uuid),
  'sem origem, o routing_source não vira field_sale');

set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('e1a00000-0000-0000-0000-000000000010', 'Sem funil',
    '(41) 98888-1005', null, null, 'MOBIPEDIDOS')$$,
  '22023', 'Este produto ainda não tem funil de vendas nesta empresa.', 'produto sem funil devolve erro claro');
select throws_ok($$select public.eva_vendedor_venda_criar('e1a00000-0000-0000-0000-000000000010', 'Origem ruim',
    '(41) 98888-1006', null, null, 'FREEMOBI', 'whatsapp')$$,
  '22023', 'Origem da venda inválida.', 'origem desconhecida é recusada');
reset role;
select is((select count(*)::integer from public.crm_leads where contact_number in ('5541988881005', '5541988881006')), 0,
  'erro de produto/origem não deixa lead gravado');

-- 4. Fila de pós-venda: só o que é do vendedor autenticado.
-- A1 (vendedor A): contrato com parcela vencida há 5 dias + pedido de retenção -> um item, retenção.
-- A2 (vendedor A): contrato que termina em 10 dias -> renewal_30d.
-- A3 (vendedor A): contrato ativado há 2 dias -> withdrawal_open (flag de arrependimento padrão ligada).
-- B1 (vendedor B): contrato com parcela vencida -> só o vendedor B vê.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id) values
  ('e1a00000-0000-0000-0000-000000000601', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000301',
   'e1a00000-0000-0000-0000-000000000303', 'Cliente A1', '5541977770001', 'e1a00000-0000-0000-0000-000000000003'),
  ('e1a00000-0000-0000-0000-000000000602', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000301',
   'e1a00000-0000-0000-0000-000000000303', 'Cliente A2', '5541977770002', 'e1a00000-0000-0000-0000-000000000003'),
  ('e1a00000-0000-0000-0000-000000000603', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000301',
   'e1a00000-0000-0000-0000-000000000303', 'Cliente A3', '5541977770003', 'e1a00000-0000-0000-0000-000000000003'),
  ('e1a00000-0000-0000-0000-000000000604', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000301',
   'e1a00000-0000-0000-0000-000000000303', 'Cliente B1', '5541977770004', 'e1a00000-0000-0000-0000-000000000005');
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id)
select ('e1a00000-0000-0000-0000-00000000070' || n)::uuid, 'e1a00000-0000-0000-0000-000000000010', 'person',
  'Cliente ' || n, '554197777000' || n, 'e1a0-test', 'c' || n
from generate_series(1, 4) n;
-- O gatilho de origem de revenda exige a unidade certificada; aqui só interessa o vínculo lead-contrato.
alter table public.eva_finance_contracts disable trigger trg_eva_revenda_contract_origin;
insert into public.eva_finance_contracts(id, empresa_id, customer_id, source_lead_id, seller_user_id, contract_number,
  status, gross_amount_cents, activated_at, ends_at, legacy_source, legacy_id) values
  ('e1a00000-0000-0000-0000-000000000801', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000701',
   'e1a00000-0000-0000-0000-000000000601', 'e1a00000-0000-0000-0000-000000000003', 'E1A-1', 'active', 9900,
   now() - interval '40 days', null, 'e1a0-test', 'k1'),
  ('e1a00000-0000-0000-0000-000000000802', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000702',
   'e1a00000-0000-0000-0000-000000000602', 'e1a00000-0000-0000-0000-000000000003', 'E1A-2', 'active', 9900,
   now() - interval '300 days', (now() at time zone 'America/Sao_Paulo')::date + 10, 'e1a0-test', 'k2'),
  ('e1a00000-0000-0000-0000-000000000803', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000703',
   'e1a00000-0000-0000-0000-000000000603', 'e1a00000-0000-0000-0000-000000000003', 'E1A-3', 'active', 9900,
   now() - interval '2 days', null, 'e1a0-test', 'k3'),
  ('e1a00000-0000-0000-0000-000000000804', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000704',
   'e1a00000-0000-0000-0000-000000000604', 'e1a00000-0000-0000-0000-000000000005', 'E1A-4', 'active', 9900,
   now() - interval '40 days', null, 'e1a0-test', 'k4');
alter table public.eva_finance_contracts enable trigger trg_eva_revenda_contract_origin;
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents,
  status, legacy_source, legacy_id) values
  ('e1a00000-0000-0000-0000-000000000901', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000801', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 5, 9900, 'overdue', 'e1a0-test', 'i1'),
  ('e1a00000-0000-0000-0000-000000000904', 'e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000804', 1,
   (now() at time zone 'America/Sao_Paulo')::date - 5, 9900, 'overdue', 'e1a0-test', 'i4');
insert into private.eva_retention_requests(empresa_id, contract_id, lead_id, reason_code, channel, status) values
  ('e1a00000-0000-0000-0000-000000000010', 'e1a00000-0000-0000-0000-000000000801',
   'e1a00000-0000-0000-0000-000000000601', 'PRICE', 'HUMAN', 'RECORDED');

select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select set_config('e1a0.qa', public.eva_seller_postsale_queue('e1a00000-0000-0000-0000-000000000010')::text, true);
reset role;
select is((select jsonb_agg(i->>'leadId' order by i->>'leadId') from jsonb_array_elements(current_setting('e1a0.qa')::jsonb->'items') i),
  '["e1a00000-0000-0000-0000-000000000601","e1a00000-0000-0000-0000-000000000602","e1a00000-0000-0000-0000-000000000603"]'::jsonb,
  'vendedor A vê só os leads dele (A1, A2, A3), nunca o B1');
select is((select i->>'reason' from jsonb_array_elements(current_setting('e1a0.qa')::jsonb->'items') i
    where i->>'leadId' = 'e1a00000-0000-0000-0000-000000000601'),
  'retention_pending', 'um item por lead: retenção pendente vence a parcela vencida');
select is((select jsonb_agg(i->>'reason' order by i->>'leadId') from jsonb_array_elements(current_setting('e1a0.qa')::jsonb->'items') i),
  '["retention_pending","renewal_30d","withdrawal_open"]'::jsonb, 'motivos: retenção, renovação em 30 dias e arrependimento aberto');

select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select set_config('e1a0.qb', public.eva_seller_postsale_queue('e1a00000-0000-0000-0000-000000000010')::text, true);
reset role;
select is((select jsonb_agg(i->>'leadId') from jsonb_array_elements(current_setting('e1a0.qb')::jsonb->'items') i),
  '["e1a00000-0000-0000-0000-000000000604"]'::jsonb, 'vendedor B vê só o lead dele, com a parcela vencida');
select is((select i->>'reason' from jsonb_array_elements(current_setting('e1a0.qb')::jsonb->'items') i), 'pix_overdue_3d',
  'parcela vencida há 5 dias vira pix_overdue_3d');

select set_config('request.jwt.claims', '{"sub":"e1a00000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_seller_postsale_queue('e1a00000-0000-0000-0000-000000000010')$$,
  '42501', null, 'quem não é da empresa não lê a fila');
reset role;

select * from finish();
rollback;
