-- Banco (rodada final, 26/10): marca como obsoletas, só por comentário, as
-- funções de ajuste de uso único que já cumpriram o papel.
--
-- Inventário de produção (somente leitura, 26/10): cada função abaixo
--   * não tem chamador no repositório (fora das migrations e dos testes),
--     nem em outra função, view, policy, valor padrão, índice ou trigger;
--   * não aparece em pg_stat_statements fora de DDL de migration;
--   * não é chamada pelo agendador da VPS nem pelos workers.
-- São os ajustes de dados de 19, 21 e 25/10 (limpeza de dados de teste e a
-- volta atrás dela, preenchimento de identidade e telefone, fusão de conversas
-- de cliente e reserva do pool de chips). Já rodaram e ficam só como registro.
--
-- Nada muda de comportamento: é COMMENT ON FUNCTION, sem DROP, sem GRANT e sem
-- REVOKE. A remoção fica para uma rodada futura, depois de 90 dias sem chamada
-- e com nova prova de não uso (hoje o banco de produção não liga
-- track_functions, então pg_stat_user_functions está vazia e não serve de prova).
-- dono: Banco.
begin;

do $$
declare
  v_fn record;
  v_texto constant text :=
    'OBSOLETA (banco, 26/10/2026): ajuste de uso único já executado. Sem chamadores no ' ||
    'repositório, nos logs de produção nem no agendador. Não apagar antes de 90 dias; a ' ||
    'remoção exige nova prova de não uso.';
begin
  for v_fn in
    select p.oid::regprocedure as assinatura
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'private'
       and p.proname in (
         'eva_cleanup_test_data_20261019',
         'eva_undo_cleanup_test_data_20261019',
         'eva_crm_phone_identity_backfill_20261019',
         'eva_customer_identity_backfill_20261021',
         'eva_customer_conversation_merge_20261021',
         'eva_chip_pool_apply_reserve_20261025'
       )
  loop
    execute format('comment on function %s is %L', v_fn.assinatura, v_texto);
  end loop;
end
$$;

commit;
