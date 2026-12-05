-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/tests/120_luto_importar.test.sql
begin;
select plan(84);

-- Frente H25 / L25: gravar no banco a carteira atual da Luto (migration
-- 202610200220). Preparo, aprovação do administrador, gravação em lote,
-- mensalidades pagas fora do sistema, em aberto fora da cobrança, vendedor,
-- idempotência, conflito que para o lote, liberação da cobrança, acordo das
-- mensalidades futuras sem cobrar em dobro, desfazer pelo import_job_id e
-- isolamento da empresa de veículos.
--
-- Todos os dados são fictícios. O CPF aberto nunca aparece: o teste usa
-- resumos (sha256 de textos de exemplo) e cópias cifradas de mentira no
-- formato v1.<iv>.<dados>, como a Edge Function luto-import manda.

-- ---------------------------------------------------------------------------
-- Dados de teste (como postgres, sem RLS)
-- ---------------------------------------------------------------------------
insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('12000000-0000-4000-8000-0000000000a1', 'Funerária Teste H25 Ltda', 'Funerária H25', 'pgtap-h25-luto', 'America/Sao_Paulo'),
  ('12000000-0000-4000-8000-0000000000a3', 'Veículos Teste H25 Ltda', 'Veículos H25', 'pgtap-h25-veiculos', 'America/Sao_Paulo');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('12000000-0000-4000-8000-0000000000f1', '12000000-0000-4000-8000-0000000000a1', 'pgtap-h25-luto', 'ACTIVE'),
  ('12000000-0000-4000-8000-0000000000f3', '12000000-0000-4000-8000-0000000000a3', 'pgtap-h25-veiculos', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('12000000-0000-4000-8000-0000000000f1', '12000000-0000-4000-8000-0000000000a1', 'funeral_assistance', 'OVERRIDE'),
  ('12000000-0000-4000-8000-0000000000f1', '12000000-0000-4000-8000-0000000000a1', 'telemedicine', 'OVERRIDE'),
  ('12000000-0000-4000-8000-0000000000f3', '12000000-0000-4000-8000-0000000000a3', 'vehicle_sales', 'OVERRIDE');

select gestor_private.apply_default_tenant_roles('12000000-0000-4000-8000-0000000000a1');
select gestor_private.apply_default_tenant_roles('12000000-0000-4000-8000-0000000000a3');
select gestor_private.apply_funeral_telemedicine_template('12000000-0000-4000-8000-0000000000a1');

insert into auth.users (id, email) values
  ('12000000-0000-4000-8000-0000000000c1', 'vendedora.h25@example.test'),
  ('12000000-0000-4000-8000-0000000000c3', 'dono.h25@example.test'),
  ('12000000-0000-4000-8000-0000000000c4', 'dono.veiculos.h25@example.test');
insert into gestor.profiles (id, full_name) values
  ('12000000-0000-4000-8000-0000000000c1', 'Vendedora H25'),
  ('12000000-0000-4000-8000-0000000000c3', 'Dono H25'),
  ('12000000-0000-4000-8000-0000000000c4', 'Dono Veículos H25')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('12000000-0000-4000-8000-0000000000e1', '12000000-0000-4000-8000-0000000000a1', '12000000-0000-4000-8000-0000000000c1'),
  ('12000000-0000-4000-8000-0000000000e3', '12000000-0000-4000-8000-0000000000a1', '12000000-0000-4000-8000-0000000000c3'),
  ('12000000-0000-4000-8000-0000000000e4', '12000000-0000-4000-8000-0000000000a3', '12000000-0000-4000-8000-0000000000c4')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('12000000-0000-4000-8000-0000000000e1'::uuid, '12000000-0000-4000-8000-0000000000a1'::uuid, 'SELLER'),
  ('12000000-0000-4000-8000-0000000000e3'::uuid, '12000000-0000-4000-8000-0000000000a1'::uuid, 'OWNER'),
  ('12000000-0000-4000-8000-0000000000e4'::uuid, '12000000-0000-4000-8000-0000000000a3'::uuid, 'OWNER')
) as m(id, org, code)
join gestor.roles r on r.organization_id = m.org and r.code = m.code;

-- Vendedor que já existe no sistema com o código da planilha (VEN-001).
insert into gestor.people (id, organization_id, full_name, status) values
  ('12000000-0000-4000-8000-0000000000b5', '12000000-0000-4000-8000-0000000000a1', 'Vendedora Exemplo Um', 'ACTIVE');
insert into gestor.employees (id, organization_id, person_id) values
  ('12000000-0000-4000-8000-0000000000d1', '12000000-0000-4000-8000-0000000000a1', '12000000-0000-4000-8000-0000000000b5');
insert into gestor.sellers (id, organization_id, employee_id, referral_code, status) values
  ('12000000-0000-4000-8000-000000000051', '12000000-0000-4000-8000-0000000000a1', '12000000-0000-4000-8000-0000000000d1', 'VEN-001', 'ACTIVE');

create function pg_temp.org() returns uuid language sql as $$ select '12000000-0000-4000-8000-0000000000a1'::uuid $$;
create function pg_temp.today() returns date language sql as $$ select gestor_private.organization_today(pg_temp.org()) $$;
create function pg_temp.month(p_offset integer) returns date language sql as $$
  select (date_trunc('month', pg_temp.today()) + make_interval(months => p_offset))::date
$$;
-- Resumo e cópia cifrada de mentira (nunca um CPF).
create function pg_temp.h(p_seed text) returns text language sql as $$
  select encode(digest('pgtap-h25:' || p_seed, 'sha256'), 'hex')
$$;
create function pg_temp.enc(p_seed text) returns text language sql as $$
  select 'v1.' || md5('iv' || p_seed || random()::text) || '.' || md5('data' || p_seed)
$$;
create function pg_temp.holder(p_seed text, p_name text, p_last4 text) returns jsonb language sql as $$
  select jsonb_build_object(
    'fullName', p_name, 'birthDate', '1968-03-12',
    'cpfHash', pg_temp.h(p_seed), 'cpfCiphertext', pg_temp.enc(p_seed), 'cpfLast4', p_last4,
    'contacts', jsonb_build_array(jsonb_build_object(
      'kind', 'PHONE', 'valueCiphertext', pg_temp.enc(p_seed || '-fone'),
      'valueHash', pg_temp.h(p_seed || '-fone'), 'valueMasked', '*******0001', 'isPrimary', true)))
$$;
create function pg_temp.installment(p_month integer, p_day integer, p_amount integer, p_paid integer) returns jsonb
language sql as $$
  select jsonb_build_object(
    'competence', to_char(pg_temp.month(p_month), 'YYYY-MM'),
    'dueDate', (pg_temp.month(p_month) + (p_day - 1))::text,
    'amountCents', p_amount,
    'paidCents', p_paid
  ) || case when p_paid > 0 then jsonb_build_object(
    'paidAt', least(pg_temp.month(p_month) + (p_day - 1), pg_temp.today())::text, 'paymentMethod', 'BOLETO')
  else '{}'::jsonb end
$$;
create function pg_temp.plan(p_code text, p_monthly integer, p_grace integer, p_tele boolean) returns jsonb
language sql as $$
  select jsonb_build_object('code', p_code, 'name', 'Plano Exemplo ' || p_code, 'monthlyCents', p_monthly,
    'graceDays', p_grace, 'includesTelemedicine', p_tele)
$$;

-- Família 1: titular, cônjuge com CPF e criança sem CPF; contrato ATIVO com
-- duas mensalidades pagas e a do mês em aberto; vendedor que já existe.
create function pg_temp.f1(p_monthly integer default 2000) returns jsonb language sql as $$
  select jsonb_build_object(
    'familyCode', 'FAM-001', 'sourceLine', 2,
    'holder', pg_temp.holder('t1', 'Ana Paula Exemplo', '4705'),
    'address', jsonb_build_object('street', 'Rua das Flores Exemplo', 'number', '120', 'neighborhood', 'Centro',
      'city', 'Cidade Exemplo', 'state', 'PR', 'postalCode', '83005000'),
    'dependents', jsonb_build_array(
      jsonb_build_object('fullName', 'Marcos Exemplo', 'birthDate', '1966-08-20', 'relationship', 'CONJUGE',
        'cpfHash', pg_temp.h('d1'), 'cpfCiphertext', pg_temp.enc('d1'), 'cpfLast4', '8722',
        'funeralCovered', true, 'telemedicineCovered', true),
      jsonb_build_object('fullName', 'Julia Exemplo', 'birthDate', '2015-02-14', 'relationship', 'FILHA',
        'funeralCovered', true, 'telemedicineCovered', false)),
    'contracts', jsonb_build_array(jsonb_build_object(
      'number', 'CT-0001', 'status', 'ATIVO', 'adhesionDate', (pg_temp.today() - 400)::text,
      'dueDay', 10, 'monthlyCents', p_monthly, 'paymentMethod', 'BOLETO',
      'plan', pg_temp.plan('PLANO-EX-2', 2000, 90, true),
      'seller', jsonb_build_object('code', 'VEN-001', 'name', 'Vendedora Exemplo Um', 'active', true),
      'installments', jsonb_build_array(
        pg_temp.installment(-2, 10, p_monthly, p_monthly),
        pg_temp.installment(-1, 10, p_monthly, p_monthly),
        pg_temp.installment(0, 10, p_monthly, 0)))))
$$;
-- Família 2: contrato ATIVO, vendedor novo (VEN-002), uma paga e uma futura.
create function pg_temp.f2() returns jsonb language sql as $$
  select jsonb_build_object(
    'familyCode', 'FAM-002', 'sourceLine', 3,
    'holder', pg_temp.holder('t2', 'Roberto Carlos Exemplo', '0940'),
    'dependents', '[]'::jsonb,
    'contracts', jsonb_build_array(jsonb_build_object(
      'number', 'CT-0002', 'status', 'ATIVO', 'adhesionDate', (pg_temp.today() - 900)::text,
      'dueDay', 5, 'monthlyCents', 1000, 'lateFeeBasisPoints', 200, 'lateInterestMonthlyBasisPoints', 100,
      'plan', pg_temp.plan('PLANO-EX-1', 1000, 0, false),
      'seller', jsonb_build_object('code', 'VEN-002', 'name', 'Vendedor Exemplo Dois', 'active', true),
      'installments', jsonb_build_array(
        pg_temp.installment(-1, 5, 1000, 1000),
        pg_temp.installment(1, 5, 1000, 0)))))
$$;
-- Família 3: contrato CANCELADO; a mensalidade depois do cancelamento não vale.
create function pg_temp.f3() returns jsonb language sql as $$
  select jsonb_build_object(
    'familyCode', 'FAM-003', 'sourceLine', 4,
    'holder', pg_temp.holder('t3', 'Luciana Ferreira Exemplo', '7371'),
    'dependents', jsonb_build_array(
      jsonb_build_object('fullName', 'Pedro Exemplo', 'birthDate', '2005-05-30', 'relationship', 'FILHO',
        'cpfHash', pg_temp.h('d3'), 'cpfCiphertext', pg_temp.enc('d3'), 'cpfLast4', '4662',
        'funeralCovered', true)),
    'contracts', jsonb_build_array(jsonb_build_object(
      'number', 'CT-0003', 'status', 'CANCELADO', 'adhesionDate', (pg_temp.today() - 600)::text,
      'cancellationDate', (pg_temp.month(-3) + 19)::text,
      'dueDay', 15, 'monthlyCents', 1000,
      'plan', pg_temp.plan('PLANO-EX-1', 1000, 0, false),
      'installments', jsonb_build_array(
        pg_temp.installment(-4, 15, 1000, 1000),
        pg_temp.installment(-2, 15, 1000, 0)))))
$$;
create function pg_temp.simple(p_code text, p_number text, p_seed text) returns jsonb language sql as $$
  select jsonb_build_object(
    'familyCode', p_code,
    'holder', pg_temp.holder(p_seed, 'Titular ' || p_code, '1234'),
    'dependents', '[]'::jsonb,
    'contracts', jsonb_build_array(jsonb_build_object(
      'number', p_number, 'status', 'ATIVO', 'adhesionDate', (pg_temp.today() - 100)::text,
      'dueDay', 20, 'monthlyCents', 1500,
      'plan', pg_temp.plan('PLANO-EX-1', 1500, 30, false),
      'installments', jsonb_build_array(pg_temp.installment(-1, 20, 1500, 1500)))))
$$;

create function pg_temp.call(p_command text, p_actor text, p_extra jsonb) returns jsonb language plpgsql as $$
declare v jsonb;
begin
  execute format('select gestor.%I($1)', p_command)
  into v
  using jsonb_build_object(
    'organizationId', pg_temp.org(),
    'actorProfileId', case p_actor
      when 'dono' then '12000000-0000-4000-8000-0000000000c3'
      when 'vendedora' then '12000000-0000-4000-8000-0000000000c1'
      else p_actor end
  ) || p_extra;
  return v;
end $$;
create function pg_temp.stage(p_sha text, p_families jsonb, p_actor text default 'vendedora') returns jsonb
language sql as $$
  select pg_temp.call('command_stage_luto_portfolio_import', p_actor, jsonb_build_object(
    'fileSha256', encode(digest(p_sha, 'sha256'), 'hex'), 'fileName', 'carteira-luto.csv', 'families', p_families))
$$;
create function pg_temp.approve(p_job uuid, p_expected integer, p_options jsonb default '{}'::jsonb, p_actor text default 'dono')
returns jsonb language sql as $$
  select pg_temp.call('command_approve_luto_portfolio_import', p_actor, jsonb_build_object(
    'importJobId', p_job, 'expectedFamilies', p_expected, 'options', p_options))
$$;
create function pg_temp.commit(p_job uuid, p_actor text default 'dono') returns jsonb language sql as $$
  select pg_temp.call('command_commit_luto_portfolio_import', p_actor, jsonb_build_object('importJobId', p_job))
$$;

create temp table t_result (k text primary key, v jsonb);
grant all on t_result to public;
create function pg_temp.r(p_k text) returns jsonb language sql as $$ select v from t_result where k = p_k $$;
create function pg_temp.job(p_k text) returns uuid language sql as $$ select (v->>'importJobId')::uuid from t_result where k = p_k $$;
create function pg_temp.sub(p_number text) returns uuid language sql as $$
  select s.id from gestor.subscriptions s join gestor.contracts c on c.id = s.contract_id
  where c.organization_id = pg_temp.org() and c.number = p_number
$$;
create function pg_temp.migration(p_number text) returns uuid language sql as $$
  select ba.id from gestor.billing_agreements ba
  where ba.organization_id = pg_temp.org() and ba.source_kind = 'MIGRATION'
    and ba.metadata->>'contractNumber' = p_number and ba.status <> 'CANCELLED'
$$;

-- ---------------------------------------------------------------------------
-- Estrutura e acesso
-- ---------------------------------------------------------------------------
select ok((select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'gestor' and c.relname = 'luto_portfolio_imports'), 'RLS no lote');
select ok((select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'gestor' and c.relname = 'luto_portfolio_import_families'), 'RLS na área de preparo');
select ok((select c.relrowsecurity from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'gestor' and c.relname = 'luto_portfolio_import_links'), 'RLS no livro da importação');
select table_privs_are('gestor', 'luto_portfolio_import_families', 'authenticated', array[]::text[],
  'usuário logado não lê a área de preparo (dados protegidos)');
select lives_ok(
  $$insert into gestor.import_jobs (organization_id, import_type, file_name, file_sha256)
    values ('12000000-0000-4000-8000-0000000000a3', 'CELOMAR_CONTRACTS', 'celomar.csv', repeat('a', 64))$$,
  'lista de tipos de import_jobs continua aceitando CELOMAR_CONTRACTS'
);

set local role authenticated;
set local request.jwt.claims to '{"sub":"12000000-0000-4000-8000-0000000000c3","role":"authenticated"}';
select throws_ok(
  $$select gestor.command_stage_luto_portfolio_import('{}'::jsonb)$$,
  '42501', null,
  'navegador não chama o comando direto (só a função luto-import, com service_role)'
);
reset role;
set local request.jwt.claims to '';

select throws_ok(
  $$select pg_temp.call('command_stage_luto_portfolio_import', '12000000-0000-4000-8000-0000000000c4',
    jsonb_build_object('organizationId', '12000000-0000-4000-8000-0000000000a3',
      'fileSha256', repeat('b', 64), 'families', '[]'::jsonb))$$,
  '42501', null,
  'empresa de veículos (Celomar) não usa a importação da carteira'
);
select throws_like(
  $$select pg_temp.stage('lote-ruim', jsonb_build_array(pg_temp.f1() #- '{holder,cpfCiphertext}'))$$,
  '%CPF do titular sem resumo protegido ou sem cópia cifrada%',
  'CPF sem cópia cifrada é recusado'
);
select throws_like(
  $$select pg_temp.stage('lote-ruim-2', jsonb_build_array(
    jsonb_set(pg_temp.f2(), '{contracts,0,lateFeeBasisPoints}', '250')))$$,
  '%multa acima de 2%',
  'multa acima de 2% (CDC) é recusada'
);

-- ---------------------------------------------------------------------------
-- 1. Preparo (sem gravar a carteira)
-- ---------------------------------------------------------------------------
insert into t_result values ('stage1', pg_temp.stage('lote-1', jsonb_build_array(pg_temp.f1(), pg_temp.f2(), pg_temp.f3())));
select is(pg_temp.r('stage1')->>'status', 'STAGED', 'lote preparado');
select is((pg_temp.r('stage1')->>'families')::integer, 3, 'três famílias no lote');
select is((pg_temp.r('stage1')->>'conflicts')::integer, 0, 'sem conflito');
select is(
  (select count(*)::integer from gestor.households where organization_id = pg_temp.org()),
  0,
  'preparar não cria família'
);
select is(
  (select count(*)::integer from gestor.luto_portfolio_import_families f
   where f.import_job_id = pg_temp.job('stage1')
     and (f.payload::text ~ '\m\d{11}\M' or f.payload::text ~ '\d{3}\.\d{3}\.\d{3}-\d{2}')),
  0,
  'área de preparo sem nenhum número com cara de CPF aberto'
);

-- ---------------------------------------------------------------------------
-- 2. Aprovação do administrador
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select pg_temp.commit(pg_temp.job('stage1'))$$,
  '55000', null,
  'gravar sem aprovação é recusado'
);
select throws_ok(
  $$select pg_temp.approve(pg_temp.job('stage1'), 3, '{}'::jsonb, 'vendedora')$$,
  '42501', null,
  'vendedora não aprova (só administrador)'
);
select throws_ok(
  $$select pg_temp.approve(pg_temp.job('stage1'), 2)$$,
  '22023', null,
  'aprovação com número de famílias diferente do preparado é recusada'
);
insert into t_result values ('approve1', pg_temp.approve(pg_temp.job('stage1'), 3));
select is(pg_temp.r('approve1')->>'status', 'APPROVED', 'administrador aprova o lote');
select is(pg_temp.r('approve1')->'options',
  '{"createFutureBilling": false, "releaseOpenInstallments": false}'::jsonb,
  'opções de cobrança desligadas por padrão');
select throws_ok(
  $$select pg_temp.commit(pg_temp.job('stage1'), 'vendedora')$$,
  '42501', null,
  'vendedora não grava o lote'
);

-- ---------------------------------------------------------------------------
-- 3. Gravação em lote
-- ---------------------------------------------------------------------------
insert into t_result values ('commit1', pg_temp.commit(pg_temp.job('stage1')));
select is(pg_temp.r('commit1')->>'status', 'COMMITTED', 'lote gravado');
select is((pg_temp.r('commit1')->'summary'->>'familiesImported')::integer, 3, 'três famílias gravadas');
select is((pg_temp.r('commit1')->'summary'->>'contractsImported')::integer, 3, 'três contratos gravados');
select is(
  (select string_agg(c.number || '=' || s.status, ',' order by c.number)
   from gestor.contracts c join gestor.subscriptions s on s.contract_id = c.id
   where c.organization_id = pg_temp.org()),
  'CT-0001=ACTIVE,CT-0002=ACTIVE,CT-0003=CANCELLED',
  'assinaturas no estado da planilha (ATIVO = ACTIVE, CANCELADO = CANCELLED)'
);
select is(
  (select s.starts_at = pg_temp.today() - 400 and s.waiting_period_ends_at = pg_temp.today() - 400 + 90
   from gestor.subscriptions s where s.id = pg_temp.sub('CT-0001')),
  true,
  'data original de adesão e carência da planilha (90 dias)'
);
select is(
  (select count(*)::integer from gestor.funeral_coverages fc
   where fc.subscription_id = pg_temp.sub('CT-0001') and fc.waiting_period_ends_at = pg_temp.today() - 400 + 90),
  (select count(*)::integer from gestor.funeral_coverages fc where fc.subscription_id = pg_temp.sub('CT-0001')),
  'coberturas com a carência da planilha'
);
select is(
  (select count(*)::integer from gestor.subscription_members where subscription_id = pg_temp.sub('CT-0001')),
  3,
  'beneficiários: titular, cônjuge e criança'
);
select is(
  (select c.legacy_source and c.status = 'ACTIVE' from gestor.contracts c
   where c.organization_id = pg_temp.org() and c.number = 'CT-0001'),
  true,
  'contrato marcado como da carteira antiga'
);
select is(
  (select count(*)::integer from gestor.people p
   where p.organization_id = pg_temp.org() and p.source = 'IMPORT' and p.cpf_hash is not null
     and p.encrypted_private_data ~ '^v1\.' and p.cpf_last4 ~ '^\d{4}$'),
  5,
  'titulares e dependentes com CPF gravados com resumo com pepper e cópia cifrada'
);
select is(
  (select p.cpf_hash from gestor.people p join gestor.households h on h.primary_person_id = p.id
   join gestor.luto_portfolio_import_links l on l.entity_id = h.id and l.entity_kind = 'FAMILY'
   where l.external_code = 'FAM-001'),
  pg_temp.h('t1'),
  'resumo do CPF do titular é o que a função mandou (mesmo cálculo da segunda via)'
);
select is(
  (select count(*)::integer from gestor.people p
   where p.organization_id = pg_temp.org() and p.full_name = 'Julia Exemplo' and p.cpf_hash is null),
  1,
  'criança sem CPF entra sem CPF'
);
select is(
  (select count(*)::integer from gestor.person_contacts pc
   join gestor.people p on p.id = pc.person_id
   where p.organization_id = pg_temp.org() and pc.value_ciphertext ~ '^v1\.'),
  3,
  'telefone do titular gravado cifrado'
);

-- Vendedor
select is(
  (select o.seller_id from gestor.orders o join gestor.contracts c on c.order_id = o.id
   where c.organization_id = pg_temp.org() and c.number = 'CT-0001'),
  '12000000-0000-4000-8000-000000000051'::uuid,
  'contrato ligado ao vendedor que já existia (mesmo código)'
);
select is(
  (select ca.owner_seller_id from gestor.customer_accounts ca
   join gestor.luto_portfolio_import_links l on l.entity_id = ca.household_id and l.entity_kind = 'FAMILY'
   where l.external_code = 'FAM-001'),
  '12000000-0000-4000-8000-000000000051'::uuid,
  'vendedor responsável pela família'
);
select is(
  (select s.status from gestor.sellers s where s.organization_id = pg_temp.org() and s.referral_code = 'VEN-002'),
  'ACTIVE',
  'vendedor novo da planilha é criado com o código dela'
);

-- Mensalidades
select is(
  (select string_agg(ro.status, ',' order by ro.sequence) from gestor.receivable_obligations ro
   where ro.billing_agreement_id = pg_temp.migration('CT-0001')),
  'PAID,PAID,' || case when pg_temp.month(0) + 9 < pg_temp.today() then 'OVERDUE' else 'OPEN' end,
  'duas pagas e a do mês em aberto'
);
select is(
  (select bool_and((ro.source_snapshot->>'imported')::boolean and (ro.source_snapshot->>'paidOutsideSystem')::boolean
     and (ro.source_snapshot->>'neverSendToGateway')::boolean and ro.invoice_id is null)
   from gestor.receivable_obligations ro
   where ro.billing_agreement_id = pg_temp.migration('CT-0001') and ro.status = 'PAID'),
  true,
  'pagas marcadas como importadas, pagas fora do sistema e sem fatura'
);
select is(
  (select ba.status from gestor.billing_agreements ba where ba.id = pg_temp.migration('CT-0001')),
  'DRAFT',
  'mensalidades importadas num acordo fora da cobrança (DRAFT)'
);
select is(
  (select string_agg(ro.status, ',' order by ro.sequence) from gestor.receivable_obligations ro
   where ro.billing_agreement_id = pg_temp.migration('CT-0003')),
  'PAID,CANCELLED',
  'contrato cancelado: em aberto depois do cancelamento não vale'
);
select is(
  (select count(*)::integer from gestor.payment_transactions pt
   join gestor.charges ch on ch.id = pt.charge_id where ch.organization_id = pg_temp.org()),
  0,
  'nenhum pagamento inventado'
);
select is(
  (select count(*)::integer from gestor.invoices where organization_id = pg_temp.org())
  + (select count(*)::integer from gestor.charges where organization_id = pg_temp.org())
  + (select count(*)::integer from gestor.integration_outbox where organization_id = pg_temp.org()),
  0,
  'nada vai ao gateway nem à integração: sem fatura, cobrança ou evento'
);
select is(
  (select count(*)::integer from gestor.app_public_payment_directory_v2 d
   where d.organization_id = pg_temp.org()),
  0,
  'mensalidade em aberto importada não aparece na segunda via'
);
select throws_like(
  $$select gestor.command_create_universal_charge(jsonb_build_object(
    'organizationId', pg_temp.org(), 'idempotencyKey', 'pgtap' || '-h25-cobra-0001', 'method', 'PIX',
    'receivableObligationId', (select ro.id from gestor.receivable_obligations ro
      where ro.billing_agreement_id = pg_temp.migration('CT-0001') and ro.status <> 'PAID')))$$,
  '%billing agreement unavailable%',
  'em aberto importada não é cobrada sem o administrador liberar'
);
select is(
  (select count(*)::integer from gestor.billing_agreements
   where organization_id = pg_temp.org() and source_kind = 'SUBSCRIPTION'),
  0,
  'sem acordo das mensalidades futuras (desligado por padrão)'
);
select is(
  (gestor_private.plan_generate_invoices(pg_temp.org(), null)->>'agreementsCreated')::integer,
  0,
  'assinatura ativa importada não começa a ser cobrada sozinha'
);
select is(
  (select count(*)::integer from gestor.subscriptions
   where organization_id = pg_temp.org() and product_code = 'TELEMEDICINE')
  + (select count(*)::integer from gestor.telemedicine_enrollments where organization_id = pg_temp.org()),
  0,
  'telemedicina não é ativada sozinha'
);
select is(
  (select s.snapshot->'telemedicine'->>'provisioning' from gestor.subscriptions s where s.id = pg_temp.sub('CT-0001')),
  'PENDENTE',
  'telemedicina do plano fica anotada como pendente'
);
select is(
  (select count(*)::integer from gestor.import_rows r where r.import_job_id = pg_temp.job('stage1')
   and r.raw_data::text ~ 'cpf'),
  0,
  'linhas do lote sem dado de CPF'
);
select is(
  (select count(*)::integer from gestor.luto_portfolio_import_families f
   where f.import_job_id = pg_temp.job('stage1') and f.payload is not null),
  0,
  'dados protegidos saem da área de preparo depois da gravação'
);

-- ---------------------------------------------------------------------------
-- 4. Idempotência: reenviar não duplica; dados diferentes param o lote
-- ---------------------------------------------------------------------------
insert into t_result values ('stage2', pg_temp.stage('lote-2', jsonb_build_array(pg_temp.f1(), pg_temp.f2(), pg_temp.f3())));
select is(
  (select string_agg(i->>'status', ',' order by i->>'familyCode') from jsonb_array_elements(pg_temp.r('stage2')->'items') i),
  'ALREADY_IMPORTED,ALREADY_IMPORTED,ALREADY_IMPORTED',
  'reenviar as mesmas famílias: já gravadas'
);
insert into t_result values ('approve2', pg_temp.approve(pg_temp.job('stage2'), 3));
insert into t_result values ('commit2', pg_temp.commit(pg_temp.job('stage2')));
select is((pg_temp.r('commit2')->'summary'->>'contractsImported')::integer, 0, 'reenvio não grava contrato de novo');
select is(
  (select count(*)::integer from gestor.households where organization_id = pg_temp.org())
  || '/' || (select count(*)::integer from gestor.contracts where organization_id = pg_temp.org())
  || '/' || (select count(*)::integer from gestor.receivable_obligations where organization_id = pg_temp.org()),
  '3/3/7',
  'nada duplicado (famílias, contratos e mensalidades)'
);
select is(
  (pg_temp.commit(pg_temp.job('stage1'))->>'alreadyCommitted')::boolean,
  true,
  'gravar de novo o mesmo lote não faz nada'
);

insert into t_result values ('stage3', pg_temp.stage('lote-3', jsonb_build_array(pg_temp.f1(2500))));
select is(pg_temp.r('stage3')->'items'->0->>'status', 'CONFLICT', 'mesmo contrato com outro valor: conflito');
select ok(
  (pg_temp.r('stage3')->'items'->0->'messages')::text like '%CT-0001 já foi gravado com outros dados%',
  'mensagem diz qual contrato, sem dado pessoal'
);
select throws_ok(
  $$select pg_temp.approve(pg_temp.job('stage3'), 1)$$,
  '23505', null,
  'lote com conflito não pode ser aprovado'
);

-- Conflito que aparece entre a aprovação e a gravação para o lote inteiro.
insert into t_result values ('stage4', pg_temp.stage('lote-4', jsonb_build_array(
  pg_temp.simple('FAM-004', 'CT-0004', 't4'), pg_temp.simple('FAM-005', 'CT-0005', 't5'))));
insert into t_result values ('approve4', pg_temp.approve(pg_temp.job('stage4'), 2));
insert into gestor.contracts (organization_id, household_id, number, contract_type, status,
  template_snapshot, product_snapshot, pricing_snapshot)
select pg_temp.org(), h.id, 'CT-0005', 'FUNERAL', 'DRAFT', '{}', '{}', '{}'
from gestor.households h where h.organization_id = pg_temp.org() limit 1;
select throws_like(
  $$select pg_temp.commit(pg_temp.job('stage4'))$$,
  '%Lote parado na família FAM-005%Nada foi gravado%',
  'dados diferentes param o lote'
);
select is(
  (select count(*)::integer from gestor.households where organization_id = pg_temp.org())
  || '/' || (select count(*)::integer from gestor.luto_portfolio_import_links
             where organization_id = pg_temp.org() and external_code = 'FAM-004'),
  '3/0',
  'lote parado não grava nem a família sem conflito'
);
select is(
  (select status from gestor.luto_portfolio_imports where import_job_id = pg_temp.job('stage4')),
  'APPROVED',
  'lote parado continua aprovado e sem gravar'
);

-- ---------------------------------------------------------------------------
-- 5. Mensalidades futuras e liberação da cobrança (escolha do administrador)
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select pg_temp.call('command_release_luto_portfolio_billing', 'vendedora', jsonb_build_object(
    'importJobId', pg_temp.job('stage1'), 'futureBilling', true))$$,
  '42501', null,
  'vendedora não libera cobrança'
);
insert into t_result values ('future2', pg_temp.call('command_release_luto_portfolio_billing', 'dono', jsonb_build_object(
  'importJobId', pg_temp.job('stage1'), 'futureBilling', true, 'contractNumbers', jsonb_build_array('CT-0002'))));
select is((pg_temp.r('future2')->>'futureAgreementsCreated')::integer, 1, 'acordo das futuras criado para CT-0002');
select is(
  (select ba.first_due_date from gestor.billing_agreements ba
   where ba.subscription_id = pg_temp.sub('CT-0002') and ba.status = 'ACTIVE'),
  gestor_private.plan_due_date(pg_temp.month(1), 5, 1),
  'futuras começam depois da última competência importada (sem cobrar em dobro)'
);
select is(
  (select count(*)::integer from gestor.receivable_obligations ro
   join gestor.billing_agreements ba on ba.id = ro.billing_agreement_id
   where ba.subscription_id = pg_temp.sub('CT-0002') and ro.period_start <= pg_temp.month(1)),
  0,
  'nenhuma competência importada é gerada de novo'
);
select is(
  (select ba.late_fee_basis_points || '/' || (ba.terms_snapshot->>'lateInterestMonthlyBasisPoints')
   from gestor.billing_agreements ba where ba.subscription_id = pg_temp.sub('CT-0002') and ba.status = 'ACTIVE'),
  '200/100',
  'multa e juros da planilha no acordo das futuras'
);
select is(
  (pg_temp.call('command_release_luto_portfolio_billing', 'dono', jsonb_build_object(
    'importJobId', pg_temp.job('stage1'), 'futureBilling', true, 'contractNumbers', jsonb_build_array('CT-0002')))
   ->>'futureAgreementsCreated')::integer,
  0,
  'pedir de novo não cria outro acordo'
);
select is(
  (select count(*)::integer from gestor.billing_agreements ba
   where ba.subscription_id = pg_temp.sub('CT-0003')),
  0,
  'contrato cancelado não ganha acordo das futuras'
);

insert into t_result values ('release1', pg_temp.call('command_release_luto_portfolio_billing', 'dono', jsonb_build_object(
  'importJobId', pg_temp.job('stage1'), 'openInstallments', true, 'contractNumbers', jsonb_build_array('CT-0001'))));
select is((pg_temp.r('release1')->>'openInstallmentsReleased')::integer, 1, 'em aberto do CT-0001 liberada');
select is(
  (select ba.status from gestor.billing_agreements ba where ba.id = pg_temp.migration('CT-0001')),
  'ACTIVE',
  'acordo das importadas passa a valer para cobrança'
);
select throws_like(
  $$select gestor.command_create_universal_charge(jsonb_build_object(
    'organizationId', pg_temp.org(), 'idempotencyKey', 'pgtap' || '-h25-cobra-0002', 'method', 'PIX',
    'receivableObligationId', (select ro.id from gestor.receivable_obligations ro
      where ro.billing_agreement_id = pg_temp.migration('CT-0001') and ro.status = 'PAID' limit 1)))$$,
  '%receivable is not open%',
  'mensalidade paga importada nunca é cobrada'
);
select lives_ok(
  $$select gestor.command_create_universal_charge(jsonb_build_object(
    'organizationId', pg_temp.org(), 'idempotencyKey', 'pgtap' || '-h25-cobra-0003', 'method', 'PIX',
    'receivableObligationId', (select ro.id from gestor.receivable_obligations ro
      where ro.billing_agreement_id = pg_temp.migration('CT-0001') and ro.status <> 'PAID')))$$,
  'em aberto liberada pode ser cobrada'
);
select is(
  (select ba.status from gestor.billing_agreements ba where ba.id = pg_temp.migration('CT-0002')),
  'DRAFT',
  'contrato não escolhido continua fora da cobrança'
);

-- ---------------------------------------------------------------------------
-- 6. Desfazer pelo import_job_id
-- ---------------------------------------------------------------------------
select throws_ok(
  $$select pg_temp.call('command_rollback_luto_portfolio_import', 'dono', jsonb_build_object(
    'importJobId', pg_temp.job('stage1'), 'reason', 'Teste de desfazer'))$$,
  '55000', null,
  'lote com cobrança emitida não é desfeito sozinho'
);

insert into t_result values ('stage6', pg_temp.stage('lote-6', jsonb_build_array(pg_temp.simple('FAM-006', 'CT-0006', 't6'))));
insert into t_result values ('approve6', pg_temp.approve(pg_temp.job('stage6'), 1));
insert into t_result values ('commit6', pg_temp.commit(pg_temp.job('stage6')));
select throws_ok(
  $$select pg_temp.call('command_rollback_luto_portfolio_import', 'vendedora', jsonb_build_object(
    'importJobId', pg_temp.job('stage6'), 'reason', 'Planilha errada'))$$,
  '42501', null,
  'vendedora não desfaz lote'
);
insert into t_result values ('rollback6', pg_temp.call('command_rollback_luto_portfolio_import', 'dono', jsonb_build_object(
  'importJobId', pg_temp.job('stage6'), 'reason', 'Planilha errada')));
select is(pg_temp.r('rollback6')->>'status', 'ROLLED_BACK', 'lote desfeito');
select is(
  (select c.status || '|' || (c.number like 'CT-0006 (desfeito %)')::text || '|' || s.status
   from gestor.contracts c join gestor.subscriptions s on s.contract_id = c.id
   join gestor.luto_portfolio_import_links l on l.entity_id = c.id and l.entity_kind = 'CONTRACT'
   where l.import_job_id = pg_temp.job('stage6')),
  'CANCELLED|true|CANCELLED',
  'contrato e assinatura cancelados, nada apagado'
);
select is(
  (select p.status from gestor.people p where p.organization_id = pg_temp.org() and p.cpf_hash = pg_temp.h('t6')),
  'INACTIVE',
  'pessoa criada pelo lote fica inativa (não é apagada)'
);
select is(
  (select count(*)::integer from gestor.import_rollback_entries
   where import_job_id = pg_temp.job('stage6') and rolled_back_at is null),
  0,
  'todas as entradas do lote marcadas como desfeitas'
);
-- Reimportar depois de desfazer reaproveita a pessoa (sem CPF duplicado).
insert into t_result values ('stage7', pg_temp.stage('lote-7', jsonb_build_array(pg_temp.simple('FAM-006', 'CT-0006', 't6'))));
select is(pg_temp.r('stage7')->'items'->0->>'status', 'NEW', 'família desfeita pode ser preparada de novo');
insert into t_result values ('approve7', pg_temp.approve(pg_temp.job('stage7'), 1));
insert into t_result values ('commit7', pg_temp.commit(pg_temp.job('stage7')));
select is(
  (select count(*)::integer || '|' || min(p.status) from gestor.people p
   where p.organization_id = pg_temp.org() and p.cpf_hash = pg_temp.h('t6')),
  '1|ACTIVE',
  'mesma pessoa reativada, sem cadastro duplicado'
);
select is(
  (select s.status from gestor.subscriptions s join gestor.contracts c on c.id = s.contract_id
   where c.organization_id = pg_temp.org() and c.number = 'CT-0006'),
  'ACTIVE',
  'contrato importado de novo com o número original'
);

-- Titular cadastrado fora da importação: conflito, nada gravado.
insert into gestor.people (organization_id, full_name, cpf_hash, status) values
  (pg_temp.org(), 'Cadastro Manual Exemplo', pg_temp.h('t8'), 'ACTIVE');
insert into gestor.households (organization_id, display_name, primary_person_id)
select pg_temp.org(), 'Família manual', id from gestor.people where cpf_hash = pg_temp.h('t8');
insert into t_result values ('stage8', pg_temp.stage('lote-8', jsonb_build_array(pg_temp.simple('FAM-008', 'CT-0008', 't8'))));
select is(pg_temp.r('stage8')->'items'->0->>'status', 'CONFLICT', 'titular já cadastrado fora da importação: conflito');

-- Lote em partes: a 2ª parte repete um contrato da 1ª.
insert into t_result values ('stage9', pg_temp.stage('lote-9', jsonb_build_array(pg_temp.simple('FAM-009', 'CT-0009', 't9'))));
insert into t_result values ('stage9b', pg_temp.call('command_stage_luto_portfolio_import', 'vendedora', jsonb_build_object(
  'importJobId', pg_temp.job('stage9'), 'families', jsonb_build_array(pg_temp.simple('FAM-010', 'CT-0009', 't10')))));
select is(
  (pg_temp.r('stage9b')->>'families')::integer || '|' ||
  (select i->>'status' from jsonb_array_elements(pg_temp.r('stage9b')->'items') i where i->>'familyCode' = 'FAM-010'),
  '2|CONFLICT',
  'lote em partes: contrato repetido em outra parte vira conflito'
);

-- Situação do lote para a tela
select is(
  (pg_temp.call('luto_portfolio_import_status', 'vendedora', jsonb_build_object('importJobId', pg_temp.job('stage1')))
   ->>'canApprove')::boolean,
  false,
  'tela sabe que a vendedora não aprova'
);
select is(
  (pg_temp.call('luto_portfolio_import_status', 'dono', jsonb_build_object('importJobId', pg_temp.job('stage1')))
   ->>'canApprove')::boolean,
  true,
  'tela sabe que o dono aprova'
);

select * from finish();
rollback;
