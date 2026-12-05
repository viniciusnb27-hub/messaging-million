-- MobiPedidos E2b: a proposta genérica (eva_product_proposal_*) não vale para MOBIPEDIDOS.
--
-- A venda do MobiPedidos é o link de venda (eva_product_sale_*, migration 20261110180200). O
-- fluxo genérico não tem tela nem cobrança para o produto, e uma proposta aceita ali geraria
-- contrato sem loja e sem mensalidade. Bloqueio conservador no guard da tabela, que cobre save,
-- send e accept de uma vez.
--
-- Só muda private.eva_product_proposals_guard (create or replace); o corpo anterior fica igual,
-- mais uma checagem no começo. Cancelar continua permitido, para fechar rascunho antigo.
-- Nada em MOBIMEDICAL ou nos outros produtos muda.
--
-- SECURITY DEFINER (justificativa): igual à função original; lê eva_products e as tabelas
-- private. Sem GRANT para nenhum papel de API; search_path vazio.
-- Rollback: forward-fix (recriar a função sem a checagem).
begin;

create or replace function private.eva_product_proposals_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.eva_products product
             where product.id = new.product_id and product.code = 'MOBIPEDIDOS')
     and not (tg_op = 'UPDATE' and new.status = 'CANCELLED') then
    raise exception 'eva_product_proposal_use_sale_link' using errcode = '22023';
  end if;
  if not exists (select 1 from public.eva_finance_customers customer
                 where customer.id = new.customer_id and customer.empresa_id = new.empresa_id) then
    raise exception 'eva_product_proposal_customer_scope' using errcode = '42501';
  end if;
  if new.product_tenant_id is not null and not exists (
    select 1 from private.eva_product_tenants tenant
    where tenant.id = new.product_tenant_id and tenant.operator_empresa_id = new.empresa_id
      and tenant.product_id = new.product_id
  ) then
    raise exception 'eva_product_proposal_tenant_scope' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' then
    if old.status in ('ACCEPTED', 'CANCELLED') then
      raise exception 'eva_product_proposal_closed' using errcode = '55000';
    end if;
    if new.empresa_id <> old.empresa_id or new.product_id <> old.product_id then
      raise exception 'eva_product_proposal_identity_immutable' using errcode = '55000';
    end if;
    new.version := old.version + 1;
    new.updated_at := now();
  end if;
  return new;
end;
$$;
revoke all on function private.eva_product_proposals_guard() from public, anon, authenticated, service_role;

commit;
