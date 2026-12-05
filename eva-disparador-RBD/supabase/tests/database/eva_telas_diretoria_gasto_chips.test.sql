-- Telas F1 (26/10): Diretoria (c_level E admin globais, membro ativo) opera
-- chips como o dono. Daniel e Michael com os IDs reais, só neste banco de teste.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

insert into auth.users (id, email) values
  ('bf5c5897-9afd-41b0-9c1c-55ba10d9cf49', 'f1-daniel@teste.invalid'),
  ('7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3', 'f1-michael@teste.invalid'),
  ('a1100000-0000-4000-8000-000000000003', 'f1-vendedor@teste.invalid'),
  ('a1100000-0000-4000-8000-000000000004', 'f1-so-clevel@teste.invalid'),
  ('a1100000-0000-4000-8000-000000000005', 'f1-supervisor@teste.invalid')
on conflict (id) do nothing;
insert into public.profiles (id, active) values
  ('bf5c5897-9afd-41b0-9c1c-55ba10d9cf49', true),
  ('7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3', true),
  ('a1100000-0000-4000-8000-000000000003', true),
  ('a1100000-0000-4000-8000-000000000004', true),
  ('a1100000-0000-4000-8000-000000000005', true)
on conflict (id) do update set active = true;

insert into public.crm_empresas (id, name, slug, active)
values ('a1100000-0000-4000-8000-0000000000e1', 'F1 Chips Teste', 'f1-chips-teste', true)
on conflict (id) do nothing;

insert into public.user_roles (user_id, role) values
  ('bf5c5897-9afd-41b0-9c1c-55ba10d9cf49', 'c_level'),
  ('bf5c5897-9afd-41b0-9c1c-55ba10d9cf49', 'admin'),
  ('7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3', 'c_level'),
  ('7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3', 'admin'),
  ('a1100000-0000-4000-8000-000000000003', 'seller'),
  ('a1100000-0000-4000-8000-000000000004', 'c_level'),
  ('a1100000-0000-4000-8000-000000000005', 'supervisor')
on conflict do nothing;

insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('a1100000-0000-4000-8000-0000000000e1', 'bf5c5897-9afd-41b0-9c1c-55ba10d9cf49', 'admin', true),
  ('a1100000-0000-4000-8000-0000000000e1', '7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3', 'admin', true),
  ('a1100000-0000-4000-8000-0000000000e1', 'a1100000-0000-4000-8000-000000000003', 'seller', true),
  ('a1100000-0000-4000-8000-0000000000e1', 'a1100000-0000-4000-8000-000000000004', 'admin', true),
  ('a1100000-0000-4000-8000-0000000000e1', 'a1100000-0000-4000-8000-000000000005', 'supervisor', true)
on conflict do nothing;

select ok(private.eva_chip_can_manage('a1100000-0000-4000-8000-0000000000e1', 'bf5c5897-9afd-41b0-9c1c-55ba10d9cf49'), 'Daniel opera chips');
select ok(private.eva_chip_can_manage('a1100000-0000-4000-8000-0000000000e1', '7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3'), 'Michael opera chips');
select ok(not private.eva_chip_can_manage('a1100000-0000-4000-8000-0000000000e1', 'a1100000-0000-4000-8000-000000000003'), 'vendedor não opera chips');
select ok(not private.eva_chip_can_manage('a1100000-0000-4000-8000-0000000000e1', 'a1100000-0000-4000-8000-000000000004'), 'c_level sem admin global não opera chips');
select ok(not private.eva_chip_can_manage('a1100000-0000-4000-8000-0000000000e1', 'a1100000-0000-4000-8000-000000000005'), 'supervisor não opera chips');
select ok(not private.eva_chip_can_manage(gen_random_uuid(), 'bf5c5897-9afd-41b0-9c1c-55ba10d9cf49'), 'Diretoria não opera chips de empresa da qual não é membro');

select set_config('request.jwt.claims', '{"sub":"bf5c5897-9afd-41b0-9c1c-55ba10d9cf49","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_my_chip_management('a1100000-0000-4000-8000-0000000000e1'), true, 'a Edge vê Daniel como quem opera chips');
reset role;
select set_config('request.jwt.claims', '{"sub":"7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3","role":"authenticated"}', true);
select is(private.eva_chip_pipeline_require_owner('a1100000-0000-4000-8000-0000000000e1'), '7ffabbf2-87c9-4ab2-b9a0-8967fd1308b3'::uuid, 'a trava do plano de chips aceita Michael');
select set_config('request.jwt.claims', '{"sub":"a1100000-0000-4000-8000-000000000003","role":"authenticated"}', true);
select throws_ok($$select private.eva_chip_pipeline_require_owner('a1100000-0000-4000-8000-0000000000e1')$$, '42501', null, 'a trava do plano de chips recusa o vendedor');
set local role authenticated;
select is(public.eva_my_chip_management('a1100000-0000-4000-8000-0000000000e1'), false, 'a Edge recusa o vendedor');
reset role;

select ok(position('eva_chip_can_manage(p_empresa_id, v_user)' in pg_get_functiondef('public.eva_chip_pipeline_overview(uuid)'::regprocedure)) > 0, 'Plano de chips mostra os botões para a Diretoria');
select ok(position('eva_is_chip_director(v_user)' in pg_get_functiondef('public.eva_salvy_provision_batch_approve(uuid,text)'::regprocedure)) > 0, 'aprovação Salvy aceita a Diretoria');

select * from finish();
rollback;
