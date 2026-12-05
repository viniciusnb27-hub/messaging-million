-- Trem 49 (correção de modelo, dono 29/10): a conta Asaas PADRÃO (o segredo eva_asaas_api_key /
-- o secret "production" da Edge, lido por eva_finance_asaas_runtime_secret) é da MOBIMEDICAL
-- (CNPJ 67.043.320/0001-08), não da EVA/Yatta. A EVA/Yatta terá conta própria depois, como
-- qualquer empresa, em private.eva_billing_accounts.
--
-- Regra: só a empresa dona da conta padrão (a que tem identidade legal com esse CNPJ) cobra por
-- ela. Empresa sem conta própria ativa (Cruzeiro, Celomar e as futuras) é recusada no checkout,
-- para o dinheiro de uma empresa nunca cair na carteira de outra. A MobiMedical segue igual.
--
-- eva_billing_default_account_allowed: só service_role (as Edges de checkout chamam antes de
-- pegar a chave). SECURITY DEFINER (justificativa): lê identidade legal e contas de cobrança,
-- fora do alcance da API; search_path vazio; só leitura; GRANT só para service_role.
-- Nenhuma tabela, flag ou dado muda.
begin;

create or replace function private.eva_billing_default_account_owner()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  -- Dona da conta Asaas padrão: MobiMedical, CNPJ 67.043.320/0001-08 (identidade legal atestada).
  select l.empresa_id
    from public.eva_finance_tenant_legal_identities l
    join public.crm_empresas e on e.id = l.empresa_id and e.active
   where l.cnpj = '67043320000108'
   limit 1;
$$;
revoke all on function private.eva_billing_default_account_owner() from public, anon, authenticated, service_role;

create or replace function public.eva_billing_default_account_allowed(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_owner uuid := private.eva_billing_default_account_owner();
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  if p_empresa_id is not null and p_empresa_id = v_owner then
    return jsonb_build_object('allowed', true, 'reason', 'default_account_owner');
  end if;
  return jsonb_build_object('allowed', false, 'reason', 'billing_account_required');
end;
$$;
revoke all on function public.eva_billing_default_account_allowed(uuid) from public, anon, authenticated;
grant execute on function public.eva_billing_default_account_allowed(uuid) to service_role;

comment on function public.eva_billing_default_account_allowed(uuid) is
  'A conta Asaas padrão é da MobiMedical (CNPJ 67043320000108). Só ela cobra por essa conta; as demais empresas precisam da própria conta de cobrança.';

commit;
