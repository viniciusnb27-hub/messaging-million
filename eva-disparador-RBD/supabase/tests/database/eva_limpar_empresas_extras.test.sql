begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- A migration roda e some: a função auxiliar não fica no banco.
select hasnt_function('private', 'eva_purge_rel_20261023', 'função auxiliar da limpeza foi removida');

-- Banco sem as empresas-alvo (CI): nada sobra delas.
select is(
  (select count(*)::integer from public.crm_empresas where id in (
    '0b708594-82dd-45e2-a962-a385d45acea6', 'c6f8e25e-a706-40a4-9fab-323fc857b067',
    'cf84e603-32d0-4fd1-b36a-3d3d2ed422b9', '3145418d-d39f-4b2c-ac37-fce75d3fc7fa')),
  0,
  'nenhuma das quatro empresas extras existe'
);

select * from finish();
rollback;
