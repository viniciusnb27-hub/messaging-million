-- Campanha de teste (20261110260000): a flag existe e os números da Diretoria não a contam.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

select has_column('public', 'blast_campaigns', 'is_test', 'a campanha tem a flag de teste');
select col_not_null('public', 'blast_campaigns', 'is_test', 'a flag nunca fica vazia');
select col_default_is('public', 'blast_campaigns', 'is_test', 'false', 'campanha nova nasce real');

select ok(
  pg_get_functiondef('public.eva_cockpit_snapshot(uuid, date, date, uuid, text, text)'::regprocedure)
    like '%and not k.is_test%',
  'o Cockpit ignora campanha de teste');
select ok(
  pg_get_functiondef('public.get_operational_report(uuid, jsonb)'::regprocedure)
    like '%campaign.empresa_id = p_empresa_id and not campaign.is_test%',
  'o relatório operacional ignora campanha de teste');

select * from finish();
rollback;
