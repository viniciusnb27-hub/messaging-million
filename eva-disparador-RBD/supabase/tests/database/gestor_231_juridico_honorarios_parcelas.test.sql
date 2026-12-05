-- GestorFlow (schema gestor) — vertical Jurídico (migration 20261106151030).
begin;
select plan(31);

-- Honorários: parcelas idempotentes (fixo e parcelado), êxito só com o
-- valor-base informado e cobrança pelo motor universal existente. Dados fictícios.

insert into gestor.organizations (id, legal_name, trade_name, slug, timezone) values
  ('23100000-0000-4000-8000-0000000000a1', 'Advocacia Honorários Ltda', 'Advocacia H', 'pgtap-jur-hon', 'America/Sao_Paulo');
insert into gestor.platform_tenants (id, organization_id, slug, status) values
  ('23100000-0000-4000-8000-0000000000f1', '23100000-0000-4000-8000-0000000000a1', 'pgtap-jur-hon', 'ACTIVE');
insert into gestor.tenant_module_entitlements (tenant_id, organization_id, module_code, source) values
  ('23100000-0000-4000-8000-0000000000f1', '23100000-0000-4000-8000-0000000000a1', 'juridico.clientes', 'OVERRIDE'),
  ('23100000-0000-4000-8000-0000000000f1', '23100000-0000-4000-8000-0000000000a1', 'juridico.honorarios', 'OVERRIDE');

select gestor_private.apply_juridico_template('23100000-0000-4000-8000-0000000000a1');

insert into auth.users (id, email) values
  ('23100000-0000-4000-8000-0000000000c1', 'socio.hon@example.test'),
  ('23100000-0000-4000-8000-0000000000c2', 'advogado.hon@example.test'),
  ('23100000-0000-4000-8000-0000000000c3', 'financeiro.hon@example.test');
insert into gestor.profiles (id, full_name) values
  ('23100000-0000-4000-8000-0000000000c1', 'Sócio H'),
  ('23100000-0000-4000-8000-0000000000c2', 'Advogado H'),
  ('23100000-0000-4000-8000-0000000000c3', 'Financeiro H')
on conflict (id) do update set full_name = excluded.full_name;
insert into gestor.organization_memberships (id, organization_id, profile_id) values
  ('23100000-0000-4000-8000-0000000000e1', '23100000-0000-4000-8000-0000000000a1', '23100000-0000-4000-8000-0000000000c1'),
  ('23100000-0000-4000-8000-0000000000e2', '23100000-0000-4000-8000-0000000000a1', '23100000-0000-4000-8000-0000000000c2'),
  ('23100000-0000-4000-8000-0000000000e3', '23100000-0000-4000-8000-0000000000a1', '23100000-0000-4000-8000-0000000000c3')
on conflict (organization_id, profile_id) do nothing;
insert into gestor.membership_roles (membership_id, role_id)
select m.id, r.id
from (values
  ('23100000-0000-4000-8000-0000000000e1'::uuid, 'LEGAL_PARTNER'),
  ('23100000-0000-4000-8000-0000000000e2'::uuid, 'LAWYER'),
  ('23100000-0000-4000-8000-0000000000e3'::uuid, 'FINANCE')
) as m(id, code)
join gestor.roles r on r.organization_id = '23100000-0000-4000-8000-0000000000a1' and r.code = m.code;

insert into gestor.people (id, organization_id, full_name, status) values
  ('23100000-0000-4000-8000-0000000000d1', '23100000-0000-4000-8000-0000000000a1', 'Cliente Pessoa H', 'ACTIVE');
insert into gestor.counterparties (
  id, organization_id, party_type, person_id, display_name, identifier_type, identifier_hash, identifier_last4
) values (
  '23100000-0000-4000-8000-0000000000b1', '23100000-0000-4000-8000-0000000000a1', 'PERSON',
  '23100000-0000-4000-8000-0000000000d1', 'Cliente Pessoa H', 'CPF', 'pgtap-jur-hon-hash', '1234'
);

create function pg_temp.as_user(p_profile text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims', case when p_profile = '' then ''
    else jsonb_build_object('sub', p_profile, 'role', 'authenticated')::text end, true);
end $$;
create function pg_temp.remember(p_key text, p_value text) returns text language sql as $$
  select set_config('pgtap_jur.' || p_key, p_value, true);
$$;
create function pg_temp.recall(p_key text) returns uuid language sql as $$
  select nullif(current_setting('pgtap_jur.' || p_key, true), '')::uuid;
$$;
create function pg_temp.fee(p_body jsonb) returns uuid language sql as $$
  select (gestor.command_legal_create_fee_agreement(
    jsonb_build_object('organizationId', '23100000-0000-4000-8000-0000000000a1',
      'matterId', pg_temp.recall('matter')) || p_body)->>'feeAgreementId')::uuid;
$$;
create function pg_temp.parcels(p_fee uuid) returns text language sql as $$
  select coalesce(string_agg(sequence || ':' || amount_cents || ':' || due_date, ',' order by sequence), '')
  from gestor.legal_fee_installments where fee_agreement_id = p_fee;
$$;

set local role authenticated;
select pg_temp.as_user('23100000-0000-4000-8000-0000000000c1');
select pg_temp.remember('client', gestor.command_legal_upsert_client(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'counterpartyId', '23100000-0000-4000-8000-0000000000b1'))->>'clientId');
select pg_temp.remember('matter', gestor.command_legal_upsert_matter(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'clientId', pg_temp.recall('client'),
  'title', 'Reclamação trabalhista fictícia', 'practiceArea', 'TRABALHISTA'))->>'matterId');

select is((select client_type from gestor.legal_clients where id = pg_temp.recall('client')), 'PF', 'cliente pessoa física');

-- ---------------------------------------------------------------------------
-- Parcelado: R$ 1.000,01 em 3 vezes, centavo que sobra na primeira
-- ---------------------------------------------------------------------------

select pg_temp.remember('parcelado', pg_temp.fee(jsonb_build_object(
  'feeType', 'INSTALLMENTS', 'totalAmountCents', '100001', 'installmentCount', '3',
  'firstDueDate', '2026-12-10', 'adjustmentIndex', 'IPCA', 'lateFeeBasisPoints', '200'))::text);
select is((select status from gestor.legal_fee_agreements where id = pg_temp.recall('parcelado')), 'DRAFT',
  'contrato nasce em rascunho, sem parcela');
select matches((select number from gestor.legal_fee_agreements where id = pg_temp.recall('parcelado')), '^HON-[0-9]{6}$',
  'contrato numerado HON-');

select is(gestor.command_legal_generate_installments(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'feeAgreementId', pg_temp.recall('parcelado')))->>'duplicate', 'false', 'primeira geração cria as parcelas');
select is(pg_temp.parcels(pg_temp.recall('parcelado')),
  '1:33335:2026-12-10,2:33333:2027-01-10,3:33333:2027-02-10',
  'três parcelas mensais, soma igual ao total');
select is(gestor.command_legal_generate_installments(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'feeAgreementId', pg_temp.recall('parcelado')))->>'duplicate', 'true', 'segunda geração não cria nada');
select is(gestor.command_legal_generate_installments(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'feeAgreementId', pg_temp.recall('parcelado')))->>'installments', '3', 'devolve as parcelas já geradas');
select is((select count(*)::integer from gestor.legal_fee_installments where fee_agreement_id = pg_temp.recall('parcelado')), 3,
  'continuam três parcelas');
select is((select status from gestor.legal_fee_agreements where id = pg_temp.recall('parcelado')), 'ACTIVE',
  'contrato ativo depois das parcelas');

-- Motor universal: um acordo MANUAL na counterparty do cliente, três obrigações OPEN
-- (conferido como postgres, sem RLS).
reset role;
select is((select b.source_kind || ':' || b.agreement_kind || ':' || b.status || ':' || b.late_fee_basis_points
           from gestor.billing_agreements b
           join gestor.legal_fee_agreements f on f.billing_agreement_id = b.id
           where f.id = pg_temp.recall('parcelado')),
  'MANUAL:FIXED_INSTALLMENTS:ACTIVE:200', 'acordo do motor universal com multa do contrato');
select is((select count(*)::integer from gestor.receivable_obligations ro
           join gestor.legal_fee_agreements f on f.billing_agreement_id = ro.billing_agreement_id
           where f.id = pg_temp.recall('parcelado') and ro.status = 'OPEN'), 3,
  'uma obrigação em aberto por parcela');
select is((select count(*)::integer from gestor.billing_agreements b
           join gestor.customer_accounts ca on ca.id = b.customer_account_id
           join gestor.legal_fee_agreements f on f.billing_agreement_id = b.id
           where f.id = pg_temp.recall('parcelado')
             and ca.counterparty_id = '23100000-0000-4000-8000-0000000000b1'), 1,
  'cobrança na conta do cliente (counterparty)');
set local role authenticated;

-- ---------------------------------------------------------------------------
-- Fixo
-- ---------------------------------------------------------------------------

select pg_temp.remember('fixo', pg_temp.fee(jsonb_build_object(
  'feeType', 'FIXED', 'totalAmountCents', '50000', 'firstDueDate', '2026-11-30'))::text);
select gestor.command_legal_generate_installments(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('fixo')));
select is(pg_temp.parcels(pg_temp.recall('fixo')), '1:50000:2026-11-30', 'fixo: uma parcela do valor total');
select throws_ok(
  $$select pg_temp.fee(jsonb_build_object('feeType', 'INSTALLMENTS', 'totalAmountCents', '1000',
    'installmentCount', '1', 'firstDueDate', '2026-12-10'))$$,
  '23514', null, 'parcelado exige ao menos duas parcelas'
);
select throws_ok(
  $$select pg_temp.fee(jsonb_build_object('feeType', 'FIXED', 'firstDueDate', '2026-12-10'))$$,
  '23514', null, 'fixo exige valor'
);

-- ---------------------------------------------------------------------------
-- Êxito: 20% sobre o valor-base informado depois
-- ---------------------------------------------------------------------------

select pg_temp.remember('exito', pg_temp.fee(jsonb_build_object(
  'feeType', 'SUCCESS', 'successBasisPoints', '2000'))::text);
select throws_ok(
  $$select gestor.command_legal_generate_installments(jsonb_build_object(
    'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('exito')))$$,
  'P0001', 'success fee needs the base amount (command_legal_set_success_base)',
  'êxito não gera parcela sem o valor-base'
);
select is((select count(*)::integer from gestor.legal_fee_installments where fee_agreement_id = pg_temp.recall('exito')), 0,
  'sem valor-base, nenhuma cobrança de êxito');
select ok((select billing_agreement_id is null from gestor.legal_fee_agreements where id = pg_temp.recall('exito')),
  'sem valor-base, nada no motor universal');

select pg_temp.as_user('23100000-0000-4000-8000-0000000000c2');
select throws_ok(
  $$select gestor.command_legal_set_success_base(jsonb_build_object(
    'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('exito'),
    'baseAmountCents', '1234567'))$$,
  '42501', null, 'advogado não informa valor-base do êxito'
);

select pg_temp.as_user('23100000-0000-4000-8000-0000000000c3');
select is(gestor.command_legal_set_success_base(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('exito'),
  'baseAmountCents', '1234567', 'dueDate', '2027-03-01'))->>'amountCents', '246913',
  'financeiro informa a base: 20% de R$ 12.345,67 = R$ 2.469,13');
select is((select installment_kind || ':' || amount_cents || ':' || due_date from gestor.legal_fee_installments
           where fee_agreement_id = pg_temp.recall('exito')), 'SUCCESS:246913:2027-03-01',
  'parcela única de êxito');
select is(gestor.command_legal_set_success_base(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('exito'),
  'baseAmountCents', '1234567'))->>'duplicate', 'true', 'mesma base de novo não cria nada');
select is((select count(*)::integer from gestor.legal_fee_installments where fee_agreement_id = pg_temp.recall('exito')), 1,
  'continua uma parcela de êxito');
select throws_ok(
  $$select gestor.command_legal_set_success_base(jsonb_build_object(
    'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('exito'),
    'baseAmountCents', '999999'))$$,
  'P0001', 'success base already informed', 'base diferente depois de informada é recusada'
);
select throws_ok(
  $$select gestor.command_legal_set_success_base(jsonb_build_object(
    'organizationId', '23100000-0000-4000-8000-0000000000a1', 'feeAgreementId', pg_temp.recall('parcelado'),
    'baseAmountCents', '1000'))$$,
  'P0001', 'fee agreement is not a success fee', 'base só vale para êxito'
);

-- ---------------------------------------------------------------------------
-- Situação de pagamento e cobrança pelo pipeline existente
-- ---------------------------------------------------------------------------

select is((select count(*)::integer from gestor.app_legal_fee_installments where payment_status = 'OPEN'), 5,
  'financeiro vê as cinco parcelas em aberto');
select pg_temp.remember('obligation', (select receivable_obligation_id::text from gestor.legal_fee_installments
  where fee_agreement_id = pg_temp.recall('parcelado') and sequence = 1));
select is(gestor.command_create_universal_charge(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'receivableObligationId', pg_temp.recall('obligation'),
  'method', 'PIX', 'asOfDate', '2026-12-01', 'chargeDueDate', '2026-12-10',
  'idempotencyKey', 'pgtap-jur-charge-1'))->>'amountCents', '33335',
  'cobrança da parcela sai do motor universal com o valor da parcela');
select is(gestor.command_create_universal_charge(jsonb_build_object(
  'organizationId', '23100000-0000-4000-8000-0000000000a1',
  'receivableObligationId', pg_temp.recall('obligation'),
  'method', 'PIX', 'asOfDate', '2026-12-01', 'chargeDueDate', '2026-12-10',
  'idempotencyKey', 'pgtap-jur-charge-1'))->>'duplicate', 'true', 'mesma chave não duplica a cobrança');
select ok((select invoice_id is not null from gestor.app_legal_fee_installments
           where receivable_obligation_id = pg_temp.recall('obligation')),
  'parcela mostra a fatura gerada');

select pg_temp.as_user('23100000-0000-4000-8000-0000000000c2');
select is((select count(*)::integer from gestor.app_legal_fee_installments), 0, 'advogado não vê parcelas');

reset role;
select pg_temp.as_user('');
select throws_ok(
  $$update gestor.legal_fee_installments set amount_cents = 1$$,
  'P0001', null, 'parcela gerada não muda, nem pelo servidor'
);

select * from finish();
rollback;
