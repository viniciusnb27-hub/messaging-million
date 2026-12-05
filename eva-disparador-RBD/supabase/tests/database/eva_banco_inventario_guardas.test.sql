-- Contrato sintético do banco: sem dado real, sem provedor.
-- Guardas do inventário de 26/10: ajustes de uso único marcados como obsoletos
-- (só comentário, sem mexer em permissão) e travas contra índice duplicado e
-- trigger registrado duas vezes na mesma tabela.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- 1. Todo ajuste de uso único que existe está marcado como obsoleto.
select is(
  (select count(*) from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private'
      and p.proname in (
        'eva_cleanup_test_data_20261019',
        'eva_undo_cleanup_test_data_20261019',
        'eva_crm_phone_identity_backfill_20261019',
        'eva_customer_identity_backfill_20261021',
        'eva_customer_conversation_merge_20261021',
        'eva_chip_pool_apply_reserve_20261025')
      and coalesce(obj_description(p.oid, 'pg_proc'), '') not like 'OBSOLETA (banco, 26/10/2026)%'),
  0::bigint,
  'todo ajuste de uso único existente está marcado como obsoleto');

-- 2. A marcação não abriu permissão: nenhum deles é executável por anon nem authenticated.
select is(
  (select count(*) from pg_proc p
     join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private'
      and p.proname in (
        'eva_cleanup_test_data_20261019',
        'eva_undo_cleanup_test_data_20261019',
        'eva_crm_phone_identity_backfill_20261019',
        'eva_customer_identity_backfill_20261021',
        'eva_customer_conversation_merge_20261021',
        'eva_chip_pool_apply_reserve_20261025')
      and (has_function_privilege('anon', p.oid, 'execute')
        or has_function_privilege('authenticated', p.oid, 'execute'))),
  0::bigint,
  'os ajustes de uso único não são executáveis por anon nem authenticated');

-- 3. Nenhum índice duplicado (mesma tabela, mesmas colunas, mesma classe, mesmo filtro) em public e private.
--    Exceção conhecida: device_empresa_assignments. A migration 20260814210000 (família "distribution",
--    que produção nunca recebeu) recria dois índices que a 20260802151000 já criou com outro nome. Em
--    produção não há duplicata; só o banco refeito pelo repositório tem. Sai da lista quando a família
--    distribution entrar em produção ou sair do repositório (ver relatório do banco, P1-3).
select is_empty(
  $$
    select i.indrelid::regclass::text, array_agg(i.indexrelid::regclass::text order by i.indexrelid::regclass::text)
      from pg_catalog.pg_index i
      join pg_catalog.pg_class c on c.oid = i.indrelid
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname in ('public', 'private') and i.indisvalid
       and c.relname <> 'device_empresa_assignments'
     group by i.indrelid, i.indkey::text, i.indclass::text,
       coalesce(pg_catalog.pg_get_expr(i.indpred, i.indrelid), ''),
       coalesce(pg_catalog.pg_get_expr(i.indexprs, i.indrelid), '')
    having count(*) > 1
  $$,
  'nenhum índice duplicado em public e private');

-- 4. Nenhum trigger novo registrado duas vezes (mesma tabela, mesma função, mesmo momento
--    e algum evento em comum). Os três casos antigos do guarda de arquivamento da
--    MobiMedical estão listados no inventário e podem continuar até a limpeza própria.
select is(
  (select coalesce(array_agg(distinct a.relname order by a.relname), '{}'::name[])
     from (
       select tg.oid, tg.tgrelid, tg.tgfoid, tg.tgtype, c.relname
         from pg_trigger tg
         join pg_class c on c.oid = tg.tgrelid
         join pg_namespace n on n.oid = c.relnamespace
        where not tg.tgisinternal and n.nspname in ('public', 'private')) a
     join (
       select tg.oid, tg.tgrelid, tg.tgfoid, tg.tgtype
         from pg_trigger tg
         join pg_class c on c.oid = tg.tgrelid
         join pg_namespace n on n.oid = c.relnamespace
        where not tg.tgisinternal and n.nspname in ('public', 'private')) b
       on a.tgrelid = b.tgrelid and a.tgfoid = b.tgfoid and a.oid < b.oid
      and (a.tgtype & 2) = (b.tgtype & 2) and (a.tgtype & 1) = (b.tgtype & 1)
      and (a.tgtype & b.tgtype & 28) <> 0
    where a.relname not in (
      'eva_client_relationships', 'eva_clinic_appointment_requests', 'eva_patient_plan_slots')),
  '{}'::name[],
  'nenhuma tabela nova com o mesmo trigger registrado duas vezes');

select * from finish();
rollback;
