-- Conciliação Asaas × EVA: policies das 3 tabelas do schema private.
--
-- As tabelas de 20261024270100 nasceram com RLS ligada e sem policy (alerta
-- rls_enabled_no_policy). Aqui entram as policies mínimas:
--   * leitura: só Diretoria (c_level) ou financeiro da empresa da linha, com
--     perfil ativo: private.eva_finance_can_access(empresa_id, false) (admin ou
--     permissão eva_finance/eva_finance_read) ou membro c_level ativo;
--   * escrita: só service_role.
--
-- Nenhum GRANT muda: authenticated continua sem USAGE no schema private e sem
-- privilégio nas tabelas; o acesso real segue pelas RPCs service_role. As
-- policies são a segunda trava caso um grant de leitura seja aberto depois.
-- Migration só aditiva; sem tabela, segredo, provedor ou Edge Function.
begin;

do $$
declare
  t text;
begin
  foreach t in array array[
    'eva_finance_asaas_reconciliation_runs',
    'eva_finance_asaas_provider_payments',
    'eva_finance_asaas_reconciliation_daily'
  ] loop
    execute format('drop policy if exists %I on private.%I', t || '_finance_read', t);
    execute format($p$
      create policy %I on private.%I for select to authenticated
      using (
        (select private.eva_finance_can_access(empresa_id, false))
        or (
          (select private.eva_profile_is_active((select auth.uid())))
          and exists (
            select 1 from public.crm_empresa_members m
            where m.empresa_id = %I.empresa_id
              and m.user_id = (select auth.uid())
              and m.active and m.role = 'c_level'
          )
        )
      )$p$, t || '_finance_read', t, t);
    execute format('drop policy if exists %I on private.%I', t || '_service_write', t);
    execute format(
      'create policy %I on private.%I for all to service_role using (true) with check (true)',
      t || '_service_write', t);
  end loop;
end
$$;

commit;
