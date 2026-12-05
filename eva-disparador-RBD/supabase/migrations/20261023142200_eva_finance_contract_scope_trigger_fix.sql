-- eva_finance_contract_scope_trigger_fix_20261022: compensatória de 20260801010000.
--
-- private.eva_finance_validate_contract_scope() atende dois gatilhos (itens de contrato e
-- alocações de venda). A condição das alocações era um único IF
--   tg_table_name = 'eva_finance_sales_allocations' and not exists (... new.beneficiary_user_id ...)
-- e o PL/pgSQL prepara a expressão inteira para a linha atual. Em
-- public.eva_finance_contract_items, que não tem beneficiary_user_id, todo INSERT/UPDATE
-- falhava com: record "new" has no field "beneficiary_user_id".
--
-- Correção: um IF por tabela, com cada campo específico só dentro do ramo da sua tabela.
-- As regras não mudam. CREATE OR REPLACE mantém dono, ACL e os dois gatilhos existentes.
-- Atenção: a produção tem migrations que o repo não tem (ver PR #611) e pode ter outra versão
-- desta função; não aplicar em produção antes da reconciliação da Fase 0.

create or replace function private.eva_finance_validate_contract_scope()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_contract_empresa uuid;
  v_offer_empresa uuid;
begin
  select empresa_id into v_contract_empresa from public.eva_finance_contracts where id = new.contract_id;
  if v_contract_empresa is null or v_contract_empresa <> new.empresa_id then
    raise exception 'Contrato deve pertencer à mesma empresa';
  end if;
  if tg_table_name = 'eva_finance_contract_items' then
    if new.offer_id is not null then
      select empresa_id into v_offer_empresa from public.eva_finance_offers where id = new.offer_id;
      if v_offer_empresa is null or v_offer_empresa <> new.empresa_id then
        raise exception 'Oferta deve pertencer à mesma empresa';
      end if;
    end if;
  elsif tg_table_name = 'eva_finance_sales_allocations' then
    if not exists (
      select 1 from public.crm_empresa_members membership
      where membership.empresa_id = new.empresa_id
        and membership.user_id = new.beneficiary_user_id
        and membership.active
    ) then
      raise exception 'Beneficiário não possui acesso ativo à empresa';
    end if;
  end if;
  return new;
end;
$$;

revoke all on function private.eva_finance_validate_contract_scope() from public, anon, authenticated;
