-- Telas F1 (26/10): Diretoria (c_level membro ativo) recebe as leituras da
-- Diretoria no vocabulário V11; admin membro lê integrações; vendedor não.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

insert into auth.users (id, email) values
  ('a1000000-0000-4000-8000-000000000001', 'f1-diretoria@teste.invalid'),
  ('a1000000-0000-4000-8000-000000000002', 'f1-admin@teste.invalid'),
  ('a1000000-0000-4000-8000-000000000003', 'f1-vendedor@teste.invalid'),
  ('a1000000-0000-4000-8000-000000000004', 'f1-fora@teste.invalid')
on conflict (id) do nothing;

insert into public.crm_empresas (id, name, slug, active)
values ('a1000000-0000-4000-8000-0000000000e1', 'F1 Teste', 'f1-teste-capacidades', true)
on conflict (id) do nothing;

insert into public.user_roles (user_id, role) values
  ('a1000000-0000-4000-8000-000000000001', 'c_level'),
  ('a1000000-0000-4000-8000-000000000002', 'admin'),
  ('a1000000-0000-4000-8000-000000000003', 'seller'),
  ('a1000000-0000-4000-8000-000000000004', 'c_level')
on conflict do nothing;

insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001', 'admin', true),
  ('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000002', 'admin', true),
  ('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000003', 'seller', true)
on conflict do nothing;

select ok('executive.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001')), 'Diretoria lê a Visão geral/Cockpit');
select ok('bi.executive.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001')), 'Diretoria lê o BI');
select ok('integrations.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001')), 'Diretoria lê Integrações, Aquecimento e Plano de chips');
select ok('campaigns:manage' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001')), 'Diretoria gerencia campanhas');
select ok(not ('integrations.salvy.manage' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001'))), 'c_level sem papel admin global não ganha gasto com chips');
select ok(private.eva_has_capability('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000001'::uuid, 'org.read'), 'resumo de equipe (overload legado) aceita a Diretoria');
select ok('integrations.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000002')), 'admin membro lê integrações');
select ok(not ('executive.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000002'))), 'admin sem c_level não ganha leituras da Diretoria');
select ok(not ('integrations.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000003'))), 'vendedor continua sem chips e aquecimento');
select ok(not ('executive.read' = any(private.eva_effective_capabilities('a1000000-0000-4000-8000-0000000000e1', 'a1000000-0000-4000-8000-000000000004'))), 'c_level sem vínculo com a empresa não ganha nada');

select * from finish();
rollback;
