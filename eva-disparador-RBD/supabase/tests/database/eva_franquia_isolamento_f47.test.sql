-- Trem 47 / F8: isolamento entre DUAS franquias sintéticas, papéis (supervisor/vendedor),
-- meu acesso (menu sem o Financeiro da Yatta), comissão I2, metas, distribuição e desconto.
-- Tudo é revertido no fim (rollback).
begin;

create extension if not exists pgtap with schema extensions;
select plan(64);

-- 01 Diretoria (dono) · 02 supervisora A (franchise_manager) · 03 supervisor B (franchise_manager)
-- 04 vendedor A (CLT) · 05 vendedor B · 06 supervisor A2 (vendedor promovido) · 07 indicador A (PJ)
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f4780000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f47-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 7) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('f4780000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Sup B','Vend A','Vend B','Sup A2','Indic A'])[n],
  'f47-user-' || n || '@example.test', true
from generate_series(1, 7) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('f4780000-0000-0000-0000-000000000010', 'F47 Franquias', 'f47-franquias', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f4780000-0000-0000-0000-000000000010', ('f4780000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 7) n
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('f4780000-0000-0000-0000-000000000001', 'c_level'),
  ('f4780000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f4780000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('f4780000-0000-0000-0000-000000000004', 'seller'),
  ('f4780000-0000-0000-0000-000000000005', 'seller'),
  ('f4780000-0000-0000-0000-000000000006', 'seller'),
  ('f4780000-0000-0000-0000-000000000007', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f4780000-0000-0000-0000-000000000001', true, 'f4780000-0000-0000-0000-000000000001', 'f47 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('f4780000-0000-0000-0000-000000000301', 'F47 pipeline', 'f4780000-0000-0000-0000-000000000001', 0,
  'f4780000-0000-0000-0000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('f4780000-0000-0000-0000-000000000302', 'f4780000-0000-0000-0000-000000000301', 'Novo', 0, 'slate',
  'f4780000-0000-0000-0000-000000000010');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id)
select 'f4780000-0000-0000-0000-000000000301', ('f4780000-0000-0000-0000-00000000000' || n)::uuid, n,
  'f4780000-0000-0000-0000-000000000010'
from unnest(array[4, 5, 6, 7]) n;

-- Duas franquias, criadas pelo dono, cada uma com seus vendedores e liberadas para venda.
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47.a', (public.eva_revenda_create('f4780000-0000-0000-0000-000000000010', 'Franquia A', 'F47-A',
  'f4780000-0000-0000-0000-000000000002', 'f47 franquia A', 'f47-create-a-01')->>'businessUnitId'), true);
select set_config('f47.b', (public.eva_revenda_create('f4780000-0000-0000-0000-000000000010', 'Franquia B', 'F47-B',
  'f4780000-0000-0000-0000-000000000003', 'f47 franquia B', 'f47-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('f4780000-0000-0000-0000-000000000010', current_setting('f47.a')::uuid,
  'f4780000-0000-0000-0000-000000000004', true, 'CLT', 'vendedor A entra', 'f47-team-a-04');
select public.eva_revenda_team_member_set('f4780000-0000-0000-0000-000000000010', current_setting('f47.a')::uuid,
  'f4780000-0000-0000-0000-000000000006', true, 'MEI', 'sup A2 entra', 'f47-team-a-06');
select public.eva_revenda_team_member_set('f4780000-0000-0000-0000-000000000010', current_setting('f47.b')::uuid,
  'f4780000-0000-0000-0000-000000000005', true, 'MEI', 'vendedor B entra', 'f47-team-b-05');
select public.eva_revenda_set_sales_ready('f4780000-0000-0000-0000-000000000010', current_setting('f47.a')::uuid,
  true, 'f47 libera A', 'f47-ready-a-01');
select public.eva_revenda_set_sales_ready('f4780000-0000-0000-0000-000000000010', current_setting('f47.b')::uuid,
  true, 'f47 libera B', 'f47-ready-b-01');
reset role;
select set_config('f47.qa', (select q.id::text from public.crm_lead_intake_queues q
  join private.eva_business_units u on u.source_commercial_team_id = q.commercial_team_id
  where u.id = current_setting('f47.a')::uuid and q.active), true);
select set_config('f47.qb', (select q.id::text from public.crm_lead_intake_queues q
  join private.eva_business_units u on u.source_commercial_team_id = q.commercial_team_id
  where u.id = current_setting('f47.b')::uuid and q.active), true);

-- Um lead em cada franquia, já com o vendedor dela.
select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status,
  assigned_seller_id, claimed_from_queue_id, claimed_at) values
  ('f4780000-0000-0000-0000-000000000401', 'f4780000-0000-0000-0000-000000000010', 'f4780000-0000-0000-0000-000000000301',
   'f4780000-0000-0000-0000-000000000302', 'Lead A', 'active', 'f4780000-0000-0000-0000-000000000004',
   current_setting('f47.qa')::uuid, now()),
  ('f4780000-0000-0000-0000-000000000402', 'f4780000-0000-0000-0000-000000000010', 'f4780000-0000-0000-0000-000000000301',
   'f4780000-0000-0000-0000-000000000302', 'Lead B', 'active', 'f4780000-0000-0000-0000-000000000005',
   current_setting('f47.qb')::uuid, now());

-- ── 1. Flags nascem desligadas ─────────────────────────────────────────────────────────────
select is(
  (select array_agg(flag_key::text || ':' || enabled::text order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.franquia_equipe', 'eva.franquia_comissao_regras', 'eva.distribuicao_franquia',
      'eva.franquia_desconto_aprovacao')),
  array['eva.distribuicao_franquia:false', 'eva.franquia_comissao_regras:false',
    'eva.franquia_desconto_aprovacao:false', 'eva.franquia_equipe:false'],
  'as quatro flags novas nascem desligadas'
);
select ok(not has_function_privilege('anon', 'public.eva_franquia_meu_acesso(uuid)', 'execute'),
  'anon não lê o acesso da franquia');
select ok(not has_function_privilege('authenticated', 'public.eva_franquia_distribuir_lead(uuid,uuid,text)', 'execute'),
  'usuário logado não chama a distribuição (só o Flow, service_role)');
select ok(not has_table_privilege('authenticated', 'private.eva_franquia_membros', 'select'),
  'membros da franquia não são lidos direto');
-- Regra de 200% da empresa: continua até a empresa ligar eva.franquia_comissao_regras.
insert into public.eva_finance_commission_rules(empresa_id, beneficiary_role, rate_bps, recurring_months,
  calculation_basis, payout_installments, requires_c_level_approval, direct_seller_payment, active, active_from)
values ('f4780000-0000-0000-0000-000000000010', 'franchise', 20000, 6, 'gross_receivable', 6, true, false, true,
  current_date - 30);
select is((select count(*)::integer from public.eva_finance_commission_rules
    where empresa_id = 'f4780000-0000-0000-0000-000000000010' and beneficiary_role = 'franchise'
      and rate_bps = 20000 and active), 1,
  'com a flag de comissão desligada a regra de 200% não muda');

-- Com as flags desligadas, as leituras novas não mostram nada e as escritas recusam.
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_franquia_comissao_prevista('f4780000-0000-0000-0000-000000000010', null, '2026-10-01')->>'enabled',
  'false', 'comissão prevista desligada não devolve números');
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000007','vendedor','PJ',true,true,'indicador entra')$$, current_setting('f47.a')),
  '42501', 'franquia_equipe_desligada', 'cadastro da equipe desligado recusa');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
select 'f4780000-0000-0000-0000-000000000010', k, true
from unnest(array['eva.franquia_equipe', 'eva.franquia_comissao_regras', 'eva.distribuicao_franquia',
  'eva.franquia_desconto_aprovacao']) k;
select is((select count(*)::integer from public.eva_finance_commission_rules
    where empresa_id = 'f4780000-0000-0000-0000-000000000010' and beneficiary_role = 'franchise'
      and rate_bps = 20000 and active), 0,
  'ao ligar a flag de comissão, a regra de 200% da empresa sai');

-- Lead que já tem vendedor interno (sem fila): a EVA não toma.
select set_config('request.jwt.claims', '{}', true);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, lifecycle_status, assigned_seller_id)
values ('f4780000-0000-0000-0000-000000000403', 'f4780000-0000-0000-0000-000000000010',
  'f4780000-0000-0000-0000-000000000301', 'f4780000-0000-0000-0000-000000000302', 'Lead interno', 'active',
  'f4780000-0000-0000-0000-000000000005');
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_franquia_distribuir_lead('f4780000-0000-0000-0000-000000000010',
    'f4780000-0000-0000-0000-000000000403', 'flow')->>'status', 'ja_atribuido',
  'lead com vendedor interno não é tomado pela distribuição');
select set_config('request.jwt.claims', '{}', true);

-- ── 2. Meu acesso: menu e Financeiro da Yatta ──────────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47.acesso_sup', public.eva_franquia_meu_acesso('f4780000-0000-0000-0000-000000000010')::text, true);
reset role;
select is(current_setting('f47.acesso_sup')::jsonb->>'papel', 'supervisor', 'a dona da franquia é supervisora');
select is(current_setting('f47.acesso_sup')::jsonb->>'somenteFranquia', 'true', 'a dona é só de franquia');
select ok(current_setting('f47.acesso_sup')::jsonb->'ocultarRotas' ? '/financeiro',
  'o Financeiro da Yatta sai do menu da supervisora');
select ok(current_setting('f47.acesso_sup')::jsonb->'menuFranquia' ? '/franquia/comissao',
  'a supervisora vê a comissão prevista da unidade');

select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47.acesso_vend', public.eva_franquia_meu_acesso('f4780000-0000-0000-0000-000000000010')::text, true);
reset role;
select is(current_setting('f47.acesso_vend')::jsonb->>'papel', 'vendedor', 'o vendedor da franquia é vendedor');
select ok(current_setting('f47.acesso_vend')::jsonb->'ocultarRotas' ? '/financeiro',
  'o Financeiro da Yatta sai do menu do vendedor de franquia');
select ok(not (current_setting('f47.acesso_vend')::jsonb->'menuFranquia' ? '/franquia/equipe'),
  'o vendedor não vê a equipe da unidade');

select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_franquia_meu_acesso('f4780000-0000-0000-0000-000000000010')->>'somenteFranquia', 'false',
  'a Diretoria não é tratada como só de franquia');
select is(public.eva_franquia_meu_acesso('f4780000-0000-0000-0000-000000000010')->'ocultarRotas', '[]'::jsonb,
  'a Diretoria continua com o Financeiro');
reset role;

-- ── 3. Cadastro da equipe (supervisor da própria unidade ou Diretoria) ─────────────────────
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000007','vendedor',null,true,true,'sem tipo de contrato')$$, current_setting('f47.a')),
  '22023', 'franquia_cadastro_incompleto', 'tipo de contrato é obrigatório');
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000007','gerente','PJ',true,true,'papel inexistente')$$, current_setting('f47.a')),
  '22023', 'franquia_cadastro_incompleto', 'dentro da franquia só existem supervisor e vendedor');
select lives_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000007','vendedor','PJ',true,true,'indicador PJ entra')$$, current_setting('f47.a')),
  'a supervisora cadastra um indicador PJ completo');
select lives_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000006','supervisor','MEI',false,true,'vira supervisor e também vende')$$, current_setting('f47.a')),
  'a supervisora promove um vendedor a supervisor');
select lives_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000004','vendedor','CLT',true,true,'vendedor A disponível')$$, current_setting('f47.a')),
  'a supervisora marca o vendedor A como disponível');
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000005','vendedor','MEI',true,true,'tenta mexer na outra')$$, current_setting('f47.b')),
  '42501', 'franquia_sem_acesso', 'a supervisora A não cadastra na franquia B');
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000005','vendedor','MEI',true,true,'puxa vendedor da outra')$$, current_setting('f47.a')),
  '23505', 'franquia_membro_em_outra_franquia', 'um vendedor ativo de B não entra em A');
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000005','vendedor','MEI',false,false,'linha inativa de outra')$$, current_setting('f47.a')),
  '22023', 'franquia_membro_fora_da_equipe', 'nem como inativo um vendedor de B entra na equipe A');
select throws_ok(format($$select public.eva_franquia_parametros_set('f4780000-0000-0000-0000-000000000010',%L,
    5000,null,null,null,null,null,'supervisora muda a comissão',null)$$, current_setting('f47.a')),
  '42501', 'franquia_comissao_so_diretoria', 'percentual e gatilho de comissão: só a Diretoria');
select lives_ok(format($$select public.eva_franquia_parametros_set('f4780000-0000-0000-0000-000000000010',%L,
    null,null,700000,null,null,null,'meta padrão da unidade',null)$$, current_setting('f47.a')),
  'a supervisora ajusta a meta padrão da unidade');
reset role;
select is((select contract_type from public.commercial_team_members m
    join private.eva_business_units u on u.source_commercial_team_id = m.team_id
    where u.id = current_setting('f47.a')::uuid and m.seller_user_id = 'f4780000-0000-0000-0000-000000000007'),
  'PJ', 'o indicador fica gravado como PJ');

select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_membro_cadastrar('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000007','vendedor','PJ',true,true,'vendedor cadastra')$$, current_setting('f47.a')),
  '42501', 'franquia_sem_acesso', 'vendedor não cadastra equipe');
select throws_ok(format($$select public.eva_franquia_disponibilidade_set('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000007',false)$$, current_setting('f47.a')),
  '42501', 'franquia_sem_acesso', 'vendedor não muda a disponibilidade de outro');
reset role;

-- O supervisor promovido (sem papel global de gestor) administra a própria unidade.
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000006","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_franquia_meu_acesso('f4780000-0000-0000-0000-000000000010')->>'papel', 'supervisor',
  'o vendedor promovido aparece como supervisor');
select lives_ok(format($$select public.eva_franquia_meta_set('f4780000-0000-0000-0000-000000000010',%L,
    'f4780000-0000-0000-0000-000000000004','2026-10-01',600000,'meta do vendedor A')$$, current_setting('f47.a')),
  'o supervisor promovido grava a meta de um vendedor');
reset role;

-- ── 4. Metas e painel: cada um só a própria franquia ───────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47.painel_a', public.eva_franquia_painel_unidade('f4780000-0000-0000-0000-000000000010',
  current_setting('f47.a')::uuid, '2026-10-01')::text, true);
select throws_ok(format($$select public.eva_franquia_painel_unidade('f4780000-0000-0000-0000-000000000010',%L,'2026-10-01')$$,
    current_setting('f47.b')),
  '42501', 'franquia_sem_acesso', 'supervisora A não vê metas/equipe da franquia B');
reset role;
select is(jsonb_array_length(current_setting('f47.painel_a')::jsonb->'equipe'), 3, 'a supervisora vê a equipe A inteira');
select is((select (e->>'metaCents')::bigint from jsonb_array_elements(current_setting('f47.painel_a')::jsonb->'equipe') e
    where e->>'userId' = 'f4780000-0000-0000-0000-000000000004'), 600000::bigint, 'meta gravada do vendedor vale');
select is((select (e->>'metaCents')::bigint||'|'||(e->>'metaOrigem') from jsonb_array_elements(current_setting('f47.painel_a')::jsonb->'equipe') e
    where e->>'userId' = 'f4780000-0000-0000-0000-000000000007'), '700000|padrao_franquia',
  'sem meta própria, vale a meta padrão da franquia');
select is((select count(*)::integer from jsonb_array_elements(current_setting('f47.painel_a')::jsonb->'equipe') e
    where e->>'userId' = 'f4780000-0000-0000-0000-000000000005'), 0, 'o vendedor de B não aparece em A');

select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_franquia_painel_unidade('f4780000-0000-0000-0000-000000000010', null, '2026-10-01')->'equipe'),
  1, 'o vendedor B vê só a própria linha');
select is((public.eva_franquia_painel_unidade('f4780000-0000-0000-0000-000000000010', null, '2026-10-01')->'parametros'->>'metaPadraoCents')::bigint,
  500000::bigint, 'franquia sem parâmetro usa a meta padrão de R$ 5.000');
select throws_ok(format($$select public.eva_franquia_painel_unidade('f4780000-0000-0000-0000-000000000010',%L,'2026-10-01')$$,
    current_setting('f47.a')),
  '42501', 'franquia_sem_acesso', 'vendedor B não vê metas da franquia A');
reset role;

select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_franquia_painel_unidade('f4780000-0000-0000-0000-000000000010',
  current_setting('f47.b')::uuid, '2026-10-01')->'equipe'), 1, 'a Diretoria vê a franquia B');
select lives_ok(format($$select public.eva_franquia_parametros_set('f4780000-0000-0000-0000-000000000010',%L,
    10000,5000,null,null,null,null,'gatilho de teste',null)$$, current_setting('f47.a')),
  'a Diretoria define percentual e gatilho da franquia A');
reset role;

-- ── 5. Leads: vendedor de uma não vê lead da outra ─────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::integer from public.crm_leads where id = 'f4780000-0000-0000-0000-000000000402'), 0,
  'vendedor A não vê o lead da franquia B');
select is((select count(*)::integer from public.crm_leads where id = 'f4780000-0000-0000-0000-000000000401'), 1,
  'vendedor A vê o próprio lead');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::integer from public.crm_leads where id = 'f4780000-0000-0000-0000-000000000401'), 0,
  'vendedor B não vê o lead da franquia A');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::integer from public.crm_leads where id = 'f4780000-0000-0000-0000-000000000401'), 0,
  'supervisor B não vê o lead da franquia A');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is((select count(*)::integer from public.crm_leads where id in ('f4780000-0000-0000-0000-000000000401',
  'f4780000-0000-0000-0000-000000000402')), 2, 'a Diretoria vê os leads das duas franquias');
reset role;

-- ── 6. Comissão I2: CLT só acima do gatilho, PJ sem gatilho; isolamento ────────────────────
set local session_replication_role = replica;
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, legacy_source, legacy_id)
values ('f4780000-0000-0000-0000-000000000501', 'f4780000-0000-0000-0000-000000000010', 'person', 'Cliente F47', 'test', 'f47-c');
insert into public.eva_finance_contracts(id, empresa_id, customer_id, seller_user_id, contract_number, status,
  gross_amount_cents, legacy_source, legacy_id, business_unit_id, commercial_snapshot) values
  ('f4780000-0000-0000-0000-000000000601', 'f4780000-0000-0000-0000-000000000010', 'f4780000-0000-0000-0000-000000000501',
   'f4780000-0000-0000-0000-000000000004', 'F47-1', 'active', 3990, 'test', 'f47-1', current_setting('f47.a')::uuid, '{}'),
  ('f4780000-0000-0000-0000-000000000602', 'f4780000-0000-0000-0000-000000000010', 'f4780000-0000-0000-0000-000000000501',
   'f4780000-0000-0000-0000-000000000004', 'F47-2', 'active', 5990, 'test', 'f47-2', current_setting('f47.a')::uuid, '{}'),
  ('f4780000-0000-0000-0000-000000000603', 'f4780000-0000-0000-0000-000000000010', 'f4780000-0000-0000-0000-000000000501',
   'f4780000-0000-0000-0000-000000000007', 'F47-3', 'active', 3990, 'test', 'f47-3', current_setting('f47.a')::uuid, '{}'),
  ('f4780000-0000-0000-0000-000000000604', 'f4780000-0000-0000-0000-000000000010', 'f4780000-0000-0000-0000-000000000501',
   'f4780000-0000-0000-0000-000000000005', 'F47-4', 'active', 3990, 'test', 'f47-4', current_setting('f47.b')::uuid, '{}');
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at)
select ('f4780000-0000-0000-0000-00000000090' || n)::uuid, 'f4780000-0000-0000-0000-000000000010',
  ('f4780000-0000-0000-0000-00000000099' || n)::uuid, 'fixture', 'f47-pay-' || n, 'confirmed',
  (array[3990, 5990, 3990, 3990])[n], ('2026-10-1' || n || ' 15:00:00+00')::timestamptz
from generate_series(1, 4) n;
insert into public.eva_finance_receivables(empresa_id, payment_id, gross_amount_cents, tax_amount_cents, net_amount_cents,
  status, available_at, source_contract_id)
select 'f4780000-0000-0000-0000-000000000010', ('f4780000-0000-0000-0000-00000000090' || n)::uuid,
  (array[3990, 5990, 3990, 3990])[n], 0, (array[3990, 5990, 3990, 3990])[n], 'available',
  ('2026-10-1' || n || ' 15:00:00+00')::timestamptz, ('f4780000-0000-0000-0000-00000000060' || n)::uuid
from generate_series(1, 4) n;
set local session_replication_role = origin;

-- Gatilho A = 5000 (centavos). Vendedor A (CLT): F47-1 3990 fica abaixo (0); F47-2 5990 rende o
-- excesso 3990+5990-5000 = 4980, em 3 parcelas de 1660. Indicador PJ: F47-3 3990 inteiro, 3 x 1330.
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47.com_a', public.eva_franquia_comissao_prevista('f4780000-0000-0000-0000-000000000010',
  current_setting('f47.a')::uuid, '2026-10-01')::text, true);
select throws_ok(format($$select public.eva_franquia_comissao_prevista('f4780000-0000-0000-0000-000000000010',%L,'2026-10-01')$$,
    current_setting('f47.b')),
  '42501', 'franquia_sem_acesso', 'supervisora A não vê a comissão da franquia B');
reset role;
select is((select (v->>'comissaoDoMesCents')::bigint from jsonb_array_elements(current_setting('f47.com_a')::jsonb->'vendedores') v
    where v->>'userId' = 'f4780000-0000-0000-0000-000000000004'), 1660::bigint,
  'CLT recebe só acima do gatilho, em terços');
select is((select (v->>'comissaoDoMesCents')::bigint||'|'||(v->>'indicador') from jsonb_array_elements(current_setting('f47.com_a')::jsonb->'vendedores') v
    where v->>'userId' = 'f4780000-0000-0000-0000-000000000007'), '1330|true',
  'indicador PJ recebe a mesma comissão sem gatilho');
select is((select count(*)::integer from jsonb_array_elements(current_setting('f47.com_a')::jsonb->'vendedores') v
    where v->>'userId' = 'f4780000-0000-0000-0000-000000000005'), 0, 'a venda da franquia B não entra na comissão de A');
select is(current_setting('f47.com_a')::jsonb->>'pagador', 'franquia', 'quem paga o funcionário é a franquia');

select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select is(jsonb_array_length(public.eva_franquia_comissao_prevista('f4780000-0000-0000-0000-000000000010', null,
  '2026-10-01')->'vendedores'), 1, 'vendedor A vê só a própria comissão');
select throws_ok(format($$select public.eva_franquia_comissao_prevista('f4780000-0000-0000-0000-000000000010',%L,'2026-10-01')$$,
    current_setting('f47.b')),
  '42501', 'franquia_sem_acesso', 'vendedor A não vê a comissão da franquia B');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select is((public.eva_franquia_comissao_prevista('f4780000-0000-0000-0000-000000000010', current_setting('f47.b')::uuid,
  '2026-10-01')->'totais'->>'comissaoDoMesCents')::bigint, 1330::bigint,
  'a Diretoria vê a comissão da franquia B (MEI sem gatilho, 100% em terços)');
reset role;

-- ── 7. Distribuição pela EVA: só ativos e disponíveis, no horário ──────────────────────────
-- Disponíveis agora: vendedor A e indicador A (A); ninguém em B. Segunda 14h de Brasília.
select is((select pick.seller_user_id from private.eva_franquia_escolher_vendedor('f4780000-0000-0000-0000-000000000010',
    '2026-11-02 17:00:00+00') pick limit 1) in ('f4780000-0000-0000-0000-000000000004'::uuid,
    'f4780000-0000-0000-0000-000000000007'::uuid), true,
  'a EVA escolhe um vendedor ativo e disponível');
select is((select count(*)::integer from private.eva_franquia_escolher_vendedor('f4780000-0000-0000-0000-000000000010',
    '2026-11-01 17:00:00+00')), 0, 'domingo (fora do horário comercial) ninguém recebe');
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select public.eva_franquia_disponibilidade_set('f4780000-0000-0000-0000-000000000010', current_setting('f47.a')::uuid,
  'f4780000-0000-0000-0000-000000000004', false);
select public.eva_franquia_disponibilidade_set('f4780000-0000-0000-0000-000000000010', current_setting('f47.a')::uuid,
  'f4780000-0000-0000-0000-000000000007', false);
reset role;
select is((select count(*)::integer from private.eva_franquia_escolher_vendedor('f4780000-0000-0000-0000-000000000010',
    '2026-11-02 17:00:00+00')), 0, 'sem disponibilidade não recebe');

-- ── 8. Desconto: vendedor pede, supervisor da unidade ou Diretoria decide ──────────────────
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select set_config('f47.pedido', public.eva_franquia_desconto_solicitar('f4780000-0000-0000-0000-000000000010', null,
  'f4780000-0000-0000-0000-000000000401', 1000, 'cliente pediu 10%')->>'pedidoId', true);
select throws_ok(format($$select public.eva_franquia_desconto_decidir('f4780000-0000-0000-0000-000000000010',%L,true)$$,
    current_setting('f47.pedido')),
  '42501', 'franquia_sem_acesso', 'vendedor não aprova desconto');
select throws_ok($$select public.eva_franquia_desconto_solicitar('f4780000-0000-0000-0000-000000000010', null,
    'f4780000-0000-0000-0000-000000000402', 1000, 'lead da outra franquia')$$,
  '22023', 'franquia_lead_nao_encontrado', 'vendedor não pede desconto para lead de outra franquia');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_desconto_decidir('f4780000-0000-0000-0000-000000000010',%L,true)$$,
    current_setting('f47.pedido')),
  '42501', 'franquia_sem_acesso', 'supervisor de outra franquia não aprova');
reset role;
select set_config('request.jwt.claims', '{"sub":"f4780000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_franquia_desconto_decidir('f4780000-0000-0000-0000-000000000010',
  current_setting('f47.pedido')::uuid, true, 'ok')->>'decididoPapel', 'supervisor', 'a supervisora da unidade aprova');
reset role;
select is((select status || '|' || decidido_por::text from private.eva_franquia_pedidos_desconto
    where id = current_setting('f47.pedido')::uuid),
  'aprovado|f4780000-0000-0000-0000-000000000002', 'fica registrado quem aprovou');

select * from finish();
rollback;
