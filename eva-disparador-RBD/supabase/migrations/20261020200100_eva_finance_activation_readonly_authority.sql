-- Ativação financeira MobiMedical: o preflight (scripts/patient-finance-activation.mjs)
-- confere se o dono é C-Level ativo com finance.management.manage pela rota
-- somente-leitura da Management API (/database/query/read-only), que roda como
-- supabase_read_only_user. Essa role não tinha EXECUTE nessas três funções e o
-- Postgres respondia "permission denied for function eva_profile_is_active"
-- (HTTP 400 -> patient_finance_upstream_http_400, run 39173253851).
--
-- GRANT só de EXECUTE, só para a role somente-leitura, só nas três assinaturas
-- usadas pelo runner. As funções são STABLE, só leem perfil/capacidade, e a role
-- já tem pg_read_all_data: nada novo fica visível e nenhuma escrita é possível.
-- Nenhum GRANT para anon/authenticated/service_role é alterado.
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'supabase_read_only_user') then
    grant usage on schema private to supabase_read_only_user;
    grant execute on function private.eva_profile_is_active(uuid) to supabase_read_only_user;
    grant execute on function private.eva_is_c_level_owner(uuid) to supabase_read_only_user;
    grant execute on function private.eva_has_capability(uuid, text, uuid)
      to supabase_read_only_user;
  end if;
end;
$$;
