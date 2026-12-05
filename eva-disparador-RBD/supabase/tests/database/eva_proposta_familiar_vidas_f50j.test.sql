-- Trem 50 / F50-J item 12: Familiar com pessoas a mais na proposta. O servidor calcula o valor
-- (Familiar + valor por pessoa a mais da tabela), recusa valor mandado pelo navegador e só aceita
-- mais de 3 vidas com a flag ligada. Sintético; tudo é revertido no fim.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

set local session_replication_role = replica;
insert into auth.users(id) values ('00000000-0000-0000-0000-000000003802');
insert into public.crm_empresas(id, name, slug, active) values
  ('00000000-0000-0000-0000-000000003801', 'Familiar Test', 'familiar-test', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('00000000-0000-0000-0000-000000003801', '00000000-0000-0000-0000-000000003802', 'seller', true);
insert into public.user_roles(user_id, role) values
  ('00000000-0000-0000-0000-000000003802', 'seller'::public.app_role);
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('00000000-0000-0000-0000-000000003810', 'Familiar Pipeline', '00000000-0000-0000-0000-000000003802', 0,
   '00000000-0000-0000-0000-000000003801');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('00000000-0000-0000-0000-000000003811', '00000000-0000-0000-0000-000000003810', 'Novo', 0, '#64748b',
   '00000000-0000-0000-0000-000000003801');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lifecycle_status) values
  ('00000000-0000-0000-0000-000000003820', '00000000-0000-0000-0000-000000003801', '00000000-0000-0000-0000-000000003810',
   '00000000-0000-0000-0000-000000003811', 'Lead Familiar', '00000000-0000-0000-0000-000000003802', 'active');
set local session_replication_role = origin;

insert into private.eva_sales_proposal_price_tiers
  (empresa_id, customer_kind, plan_code, min_lives, max_lives, unit_amount_cents, source, effective_from,
   extra_person_amount_cents, extra_person_max_lives)
values
  ('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', 3, 3, 8990, 'test', date '2026-10-15', 1900, 5);

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-000000003802', true);
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-000000003802","role":"authenticated"}', true);

select is(
  (public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', null)->>'monthlyAmountCents')::bigint,
  8990::bigint, 'Familiar sem pessoas a mais continua R$ 89,90');
select is(
  (public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', null)->>'extraPersonAmountCents')::integer,
  1900, 'a regra de pessoa a mais vem da tabela, não do código');
select throws_ok(
  $$select public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', 4)$$,
  '22023', 'sales_proposal_family_lives_disabled', 'mais de 3 vidas está desligado por padrão');

-- Flag ligada para a empresa de teste.
reset role;
insert into private.eva_feature_flag_overrides(flag_key, empresa_id, enabled)
values ('eva.proposta_familiar_vidas', '00000000-0000-0000-0000-000000003801', true);

select is(
  (public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', 4)->>'monthlyAmountCents')::bigint,
  10890::bigint, '4 vidas = Familiar + 1 pessoa a mais');
select is(
  (public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', 5)->>'monthlyAmountCents')::bigint,
  12790::bigint, '5 vidas = Familiar + 2 pessoas a mais');
select throws_ok(
  $$select public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', 6)$$,
  '22023', 'sales_proposal_plan_invalid', 'acima do máximo da regra do produto é recusado');
select throws_ok(
  $$select public.eva_seller_proposal_quote('00000000-0000-0000-0000-000000003801', 'PERSON', 'FAMILY', 2)$$,
  '22023', 'sales_proposal_plan_invalid', 'abaixo de 3 vidas no Familiar é recusado');

-- Cliente mandando um valor errado: o servidor recusa o campo e grava o preço dele.
select throws_ok(
  $$select public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003801', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003820', 'customerKind', 'PERSON', 'planCode', 'FAMILY',
    'lives', 4, 'holderCpf', '52998224725', 'monthlyAmountCents', 100))$$,
  '22023', 'sales_proposal_unknown_fields', 'valor mandado pelo navegador é recusado');
select is(
  public.eva_seller_proposal_save('00000000-0000-0000-0000-000000003801', jsonb_build_object(
    'leadId', '00000000-0000-0000-0000-000000003820', 'customerKind', 'PERSON', 'planCode', 'FAMILY',
    'lives', 4, 'holderCpf', '52998224725'))->>'status',
  'DRAFT', 'proposta Familiar de 4 vidas é gravada');
select is(
  (select monthly_amount_cents::text || '/' || lives::text from private.eva_sales_proposals
    where lead_id = '00000000-0000-0000-0000-000000003820'),
  '10890/4', 'gravada com o valor certo calculado no servidor (R$ 108,90, 4 vidas)');

select * from finish();
rollback;
