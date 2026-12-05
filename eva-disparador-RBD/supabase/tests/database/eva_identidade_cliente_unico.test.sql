-- 20261023130000_eva_identidade_cliente_unico: synthetic, rolled back, no provider effect.
-- One client per company found by canonical phone, CPF or CNPJ; repeated leads are linked,
-- never deleted; nothing crosses companies; the browser never reads CPF.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── 1. Telefone canônico: 55 + DDD + 9 dígitos ───────────────────────────────────────────
select extensions.is(private.eva_phone_br_canonical('41 9999-0000'), '5541999990000',
  'a mobile without 55 and without the 9 gets both');
select extensions.is(private.eva_phone_br_canonical('+55 (41) 99999-0000'), '5541999990000',
  'a formatted mobile with 55 is the same number');
select extensions.is(private.eva_phone_br_canonical('+55 41 9999-0000'), '5541999990000',
  '55 + DDD + 8 digits of a mobile gets the 9');
select extensions.is(private.eva_phone_br_canonical('5541999990000'), '5541999990000',
  'the canonical form is unchanged (idempotent)');
select extensions.is(private.eva_phone_br_canonical('041 99999 0000'), '5541999990000',
  'the trunk 0 before the DDD is dropped');
select extensions.is(private.eva_phone_br_canonical('0055 41 99999-0000'), '5541999990000',
  'the international 00 prefix is dropped');
select extensions.is(private.eva_phone_br_canonical('(41) 3333-4444'), '554133334444',
  'a landline keeps 8 digits after the DDD');
select extensions.is(private.eva_phone_br_canonical('(55) 99999-0000'), '5555999990000',
  'DDD 55 (RS) is not confused with the country code');
select extensions.ok(private.eva_phone_br_canonical('123') is null, 'too short is invalid');
select extensions.ok(private.eva_phone_br_canonical('(10) 99999-0000') is null, 'DDD 10 is invalid');
select extensions.ok(private.eva_phone_br_canonical('41 89999-0000') is null,
  '11 national digits that are not a mobile are invalid');
select extensions.ok(private.eva_phone_br_canonical('+1 415 555 0100') is null,
  'a foreign number is not a Brazilian phone');
select extensions.ok(private.eva_phone_br_canonical(null) is null, 'null stays null');

-- ── 2. CNPJ numérico e alfanumérico ──────────────────────────────────────────────────────
select extensions.is(private.eva_cnpj_canonical('11.222.333/0001-81'), '11222333000181',
  'a numeric CNPJ with valid check digits');
select extensions.is(private.eva_cnpj_canonical('12.abc.345/01de-35'), '12ABC34501DE35',
  'an alphanumeric CNPJ (Receita 2026) with valid check digits, upper case');
select extensions.ok(private.eva_cnpj_canonical('11.222.333/0001-82') is null, 'a wrong check digit is invalid');
select extensions.ok(private.eva_cnpj_canonical('00000000000000') is null, 'repeated digits are invalid');

-- ── 3. Permissões ────────────────────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_customer_identity_attach(uuid,uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_customer_identity_resolve(uuid,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_customer_identity_backfill_20261021(uuid,boolean,integer)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_customer_identity_attach(uuid,uuid,text,text,text)', 'EXECUTE'),
  'the browser cannot attach, resolve or backfill identities'
);
select extensions.ok(
  has_function_privilege('service_role', 'private.eva_customer_identity_attach(uuid,uuid,text,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'private.eva_customer_identity_resolve(uuid,text,text,text)', 'EXECUTE'),
  'the EVA backend (service_role) attaches and resolves'
);
select extensions.ok(
  not has_table_privilege('authenticated', 'private.eva_customer_documents', 'SELECT')
  and not has_table_privilege('anon', 'private.eva_customer_documents', 'SELECT'),
  'the browser has no privilege on CPF/CNPJ documents'
);
select extensions.ok(
  has_table_privilege('authenticated', 'public.crm_lead_duplicate_links', 'SELECT')
  and not has_table_privilege('authenticated', 'public.crm_lead_duplicate_links', 'INSERT')
  and not has_table_privilege('authenticated', 'public.crm_lead_duplicate_links', 'UPDATE')
  and not has_table_privilege('authenticated', 'public.crm_lead_duplicate_links', 'DELETE')
  and not has_table_privilege('anon', 'public.crm_lead_duplicate_links', 'SELECT'),
  'duplicate links are read-only for signed-in users and closed to anon'
);
select extensions.ok(
  (select relrowsecurity from pg_class where oid = 'public.crm_lead_duplicate_links'::regclass)
  and (select relrowsecurity from pg_class where oid = 'private.eva_customer_documents'::regclass),
  'both new tables have RLS on'
);
select extensions.ok(
  not (select prosecdef from pg_proc where oid = 'public.crm_find_lead_duplicates(uuid)'::regprocedure),
  'crm_find_lead_duplicates stays SECURITY INVOKER'
);

-- ── Fixtures ─────────────────────────────────────────────────────────────────────────────
insert into auth.users(id, email) values
  ('16000000-0000-4000-8000-00000000000a', 'identidade-seller-a@example.invalid'),
  ('16000000-0000-4000-8000-00000000000b', 'identidade-seller-b@example.invalid');
insert into public.profiles(id, name, active) values
  ('16000000-0000-4000-8000-00000000000a', 'Vendedor A', true),
  ('16000000-0000-4000-8000-00000000000b', 'Vendedor B', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('16000000-0000-4000-8000-00000000000a', 'seller'::public.app_role),
  ('16000000-0000-4000-8000-00000000000b', 'seller'::public.app_role);
insert into public.crm_empresas(id, name, slug, active) values
  ('26000000-0000-4000-8000-00000000000a', 'Identidade A', 'identidade-a', true),
  ('26000000-0000-4000-8000-00000000000b', 'Identidade B', 'identidade-b', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('26000000-0000-4000-8000-00000000000a', '16000000-0000-4000-8000-00000000000a', 'seller', true),
  ('26000000-0000-4000-8000-00000000000b', '16000000-0000-4000-8000-00000000000b', 'seller', true);

set local session_replication_role = replica;
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('76000000-0000-4000-8000-00000000000a', 'Funil A', '16000000-0000-4000-8000-00000000000a', 0, '26000000-0000-4000-8000-00000000000a'),
  ('76000000-0000-4000-8000-00000000000b', 'Funil B', '16000000-0000-4000-8000-00000000000b', 0, '26000000-0000-4000-8000-00000000000b');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('77000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', 'Novo', 0, '#64748b', '26000000-0000-4000-8000-00000000000a'),
  ('77000000-0000-4000-8000-00000000000b', '76000000-0000-4000-8000-00000000000b', 'Novo', 0, '#64748b', '26000000-0000-4000-8000-00000000000b');

insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('76000000-0000-4000-8000-00000000000a', '16000000-0000-4000-8000-00000000000a', 0, '26000000-0000-4000-8000-00000000000a'),
  ('76000000-0000-4000-8000-00000000000b', '16000000-0000-4000-8000-00000000000b', 0, '26000000-0000-4000-8000-00000000000b');

-- Leads go in with triggers off (the seller FK needs pipeline_sellers); touching
-- contact_number with triggers ON then runs the new trigger, the first lead first.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id) values
  ('86000000-0000-4000-8000-0000000000a1', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Cliente sem 55 e sem 9', '41 9999-0000', '16000000-0000-4000-8000-00000000000a');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id) values
  ('86000000-0000-4000-8000-0000000000a2', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Mesmo cliente repetido', '+55 (41) 99999-0000', '16000000-0000-4000-8000-00000000000a'),
  ('86000000-0000-4000-8000-0000000000a3', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Outro número, mesmo CPF', '21 97777-6666', '16000000-0000-4000-8000-00000000000a'),
  ('86000000-0000-4000-8000-0000000000a4', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Cliente da proposta', null, '16000000-0000-4000-8000-00000000000a'),
  ('86000000-0000-4000-8000-0000000000b1', '26000000-0000-4000-8000-00000000000b', '76000000-0000-4000-8000-00000000000b', '77000000-0000-4000-8000-00000000000b', 'Mesmo número, outra empresa', '41 9999-0000', '16000000-0000-4000-8000-00000000000b');
set local session_replication_role = origin;
update public.crm_leads set contact_number = contact_number
  where id = '86000000-0000-4000-8000-0000000000a1';
update public.crm_leads set contact_number = contact_number
  where id in ('86000000-0000-4000-8000-0000000000a2', '86000000-0000-4000-8000-0000000000a3',
    '86000000-0000-4000-8000-0000000000a4', '86000000-0000-4000-8000-0000000000b1');

-- ── 4. Telefone canônico na ficha; leads repetidos viram vínculo ─────────────────────────
select extensions.is(
  (select lead_id from public.crm_lead_identities
    where empresa_id = '26000000-0000-4000-8000-00000000000a' and kind = 'phone_br' and canonical_value = '5541999990000'),
  '86000000-0000-4000-8000-0000000000a1'::uuid,
  'the first lead owns the canonical phone 5541999990000'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_duplicate_links
    where lead_id = '86000000-0000-4000-8000-0000000000a2' and canonical_lead_id = '86000000-0000-4000-8000-0000000000a1'
      and matched_on = 'phone_br' and status = 'PROPOSED'),
  1,
  'the repeated lead "+55 (41) 99999-0000" is linked to the first one, not deleted'
);
select extensions.is(
  (select count(*)::integer from public.crm_leads where id in (
    '86000000-0000-4000-8000-0000000000a1', '86000000-0000-4000-8000-0000000000a2')),
  2,
  'both leads still exist'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities
    where lead_id = '86000000-0000-4000-8000-0000000000a1' and kind = 'phone'),
  1,
  'the legacy digits-only phone identity is untouched (still one per lead)'
);

-- ── 5. Vários telefones por cliente ──────────────────────────────────────────────────────
select extensions.is(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1',
    'phone_br', '(11) 98888-7777', 'test')->>'status',
  'attached',
  'a second phone is attached to the same client'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities
    where lead_id = '86000000-0000-4000-8000-0000000000a1' and kind = 'phone_br'),
  2,
  'the client has two canonical phones'
);
select extensions.is(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1',
    'phone_br', '11988887777', 'test')->>'status',
  'already',
  'attaching the same phone again changes nothing'
);

-- ── 6. MEI: CPF do dono + CNPJ no mesmo cliente ──────────────────────────────────────────
select extensions.is(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1',
    'cpf', '529.982.247-25', 'test')->>'status',
  'attached',
  'the owner CPF is attached'
);
select extensions.is(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1',
    'cnpj', '11.222.333/0001-81', 'test')->>'status',
  'attached',
  'the MEI CNPJ is attached to the same client'
);
select extensions.ok(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1',
    'cpf', '529.982.247-25', 'test')::text !~ '52998224725',
  'the attach result never carries the CPF'
);
select extensions.is(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1',
    'cpf', '111.111.111-11', 'test')->>'status',
  'invalid',
  'an invalid CPF is refused without error'
);
select extensions.is(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000a', null, '52998224725', null)->>'leadId',
  '86000000-0000-4000-8000-0000000000a1',
  'resolve by CPF finds the client'
);
select extensions.is(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000a', null, null, '11222333000181')->>'leadId',
  '86000000-0000-4000-8000-0000000000a1',
  'resolve by CNPJ finds the same client'
);
select extensions.is(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000a', '(41) 9999-0000', '529.982.247-25', '11222333000181')->>'conflict',
  'false',
  'phone, CPF and CNPJ agree on one client'
);

-- ── 7. O mesmo CPF em outro lead: vínculo, sem mover ─────────────────────────────────────
select extensions.is(
  private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a3',
    'cpf', '52998224725', 'test')->>'status',
  'duplicate',
  'the same CPF on another lead is reported as a duplicate'
);
select extensions.is(
  (select count(*)::integer from private.eva_customer_documents
    where empresa_id = '26000000-0000-4000-8000-00000000000a' and kind = 'cpf' and document = '52998224725'
      and lead_id = '86000000-0000-4000-8000-0000000000a1'),
  1,
  'the CPF stays with the first client'
);
select extensions.is(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000a', '21 97777-6666', '52998224725', null)->>'conflict',
  'true',
  'resolve flags a conflict when phone and CPF point at different leads'
);
select extensions.is(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000a', '21 97777-6666', '52998224725', null)->>'leadId',
  '86000000-0000-4000-8000-0000000000a1',
  'the CPF wins over the phone'
);

-- ── 8. Isolamento entre empresas ─────────────────────────────────────────────────────────
select extensions.is(
  (select lead_id from public.crm_lead_identities
    where empresa_id = '26000000-0000-4000-8000-00000000000b' and kind = 'phone_br' and canonical_value = '5541999990000'),
  '86000000-0000-4000-8000-0000000000b1'::uuid,
  'company B has its own client with the same phone'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_duplicate_links
    where lead_id = '86000000-0000-4000-8000-0000000000b1' or canonical_lead_id = '86000000-0000-4000-8000-0000000000b1'),
  0,
  'no duplicate link crosses companies'
);
select extensions.ok(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000b', null, '52998224725', null)->>'leadId' is null,
  'company B cannot find the CPF of company A'
);
select extensions.throws_ok(
  $$select private.eva_customer_identity_attach('26000000-0000-4000-8000-00000000000b', '86000000-0000-4000-8000-0000000000a1', 'cpf', '52998224725', 'test')$$,
  '42501',
  'customer_identity_lead_outside_empresa',
  'a lead of company A cannot be attached under company B'
);
select extensions.throws_ok(
  $$insert into public.crm_lead_duplicate_links(empresa_id, lead_id, canonical_lead_id, matched_on, source)
    values ('26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a1', '86000000-0000-4000-8000-0000000000b1', 'phone_br', 'test')$$,
  '42501',
  'customer_identity_lead_outside_empresa',
  'a duplicate link between companies is refused'
);

-- ── 9. Proposta do vendedor liga o CPF ───────────────────────────────────────────────────
insert into private.eva_sales_proposals(
  empresa_id, lead_id, seller_user_id, customer_kind, plan_code, lives, unit_amount_cents,
  monthly_amount_cents, price_tier, holder_cpf_digits
) values (
  '26000000-0000-4000-8000-00000000000a', '86000000-0000-4000-8000-0000000000a4', '16000000-0000-4000-8000-00000000000a',
  'PERSON', 'INDIVIDUAL', 1, 4990, 4990, '{}'::jsonb, '11144477735'
);
select extensions.is(
  private.eva_customer_identity_resolve('26000000-0000-4000-8000-00000000000a', null, '111.444.777-35', null)->>'leadId',
  '86000000-0000-4000-8000-0000000000a4',
  'saving a proposal attaches the holder CPF to the lead'
);

-- ── 10. Backfill: prévia não muda nada, aplicar é idempotente ────────────────────────────
set local session_replication_role = replica;
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('86000000-0000-4000-8000-0000000000c1', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Legado fixo', '(41) 3333-4444'),
  ('86000000-0000-4000-8000-0000000000c2', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Legado fixo repetido', '554133334444'),
  ('86000000-0000-4000-8000-0000000000c3', '26000000-0000-4000-8000-00000000000a', '76000000-0000-4000-8000-00000000000a', '77000000-0000-4000-8000-00000000000a', 'Legado celular', '41 8888-1111');
set local session_replication_role = origin;

create temp table identity_backfill_runs as
select 'preview' as run, private.eva_customer_identity_backfill_20261021('26000000-0000-4000-8000-00000000000a') as result;
select extensions.is((select result->'counts' from identity_backfill_runs where run = 'preview'),
  '{"phone_br.attached": 2, "phone_br.duplicate": 1}'::jsonb,
  'preview counts exactly two new phones and one repeated lead');
select extensions.is(
  (select count(*)::integer from public.crm_lead_identities where lead_id in (
    '86000000-0000-4000-8000-0000000000c1', '86000000-0000-4000-8000-0000000000c2', '86000000-0000-4000-8000-0000000000c3')),
  0,
  'preview changes nothing'
);
insert into identity_backfill_runs
select 'apply', private.eva_customer_identity_backfill_20261021('26000000-0000-4000-8000-00000000000a', true);
select extensions.is(
  (select canonical_value from public.crm_lead_identities
    where lead_id = '86000000-0000-4000-8000-0000000000c3' and kind = 'phone_br'),
  '5541988881111',
  'apply attaches the canonical phone of a legacy lead'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_duplicate_links
    where lead_id = '86000000-0000-4000-8000-0000000000c2' and canonical_lead_id = '86000000-0000-4000-8000-0000000000c1'),
  1,
  'apply links the repeated legacy lead to the first one'
);
insert into identity_backfill_runs
select 'again', private.eva_customer_identity_backfill_20261021('26000000-0000-4000-8000-00000000000a', true);
select extensions.is((select (result->>'processed')::integer from identity_backfill_runs where run = 'again'), 0,
  'a second apply has nothing left to do');

-- ── 11. A ficha, como vendedor logado ────────────────────────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claim.sub', '16000000-0000-4000-8000-00000000000a', true);
select set_config('request.jwt.claims', '{"sub":"16000000-0000-4000-8000-00000000000a","role":"authenticated"}', true);

select extensions.ok(
  exists (
    select 1 from public.crm_find_lead_duplicates('86000000-0000-4000-8000-0000000000a1') duplicate
    where duplicate.lead_id = '86000000-0000-4000-8000-0000000000a2' and 'phone_br' = any(duplicate.matched_on)
  ),
  '"41 9999-0000" and "+55 (41) 99999-0000" show as the same client in the History tab'
);
select extensions.ok(
  exists (
    select 1 from public.crm_find_lead_duplicates('86000000-0000-4000-8000-0000000000a3') duplicate
    where duplicate.lead_id = '86000000-0000-4000-8000-0000000000a1' and 'cpf' = any(duplicate.matched_on)
  ),
  'a lead with the same CPF shows as a duplicate from either side'
);
select extensions.is(
  (select count(*)::integer from public.crm_lead_duplicate_links),
  3,
  'seller A reads the duplicate links of company A'
);
select extensions.throws_ok(
  $$select * from private.eva_customer_documents$$,
  '42501',
  null,
  'the signed-in seller cannot read CPF/CNPJ documents'
);

select set_config('request.jwt.claim.sub', '16000000-0000-4000-8000-00000000000b', true);
select set_config('request.jwt.claims', '{"sub":"16000000-0000-4000-8000-00000000000b","role":"authenticated"}', true);
select extensions.is(
  (select count(*)::integer from public.crm_lead_duplicate_links),
  0,
  'seller B sees no duplicate link of company A'
);
select extensions.is(
  (select count(*)::integer from public.crm_find_lead_duplicates('86000000-0000-4000-8000-0000000000a1')),
  0,
  'seller B gets no duplicate of a lead of company A'
);
reset role;

select * from extensions.finish();
rollback;
