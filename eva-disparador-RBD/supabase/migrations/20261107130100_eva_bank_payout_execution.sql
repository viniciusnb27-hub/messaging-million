-- Execução da ordem aprovada pela conta bancária: claim atômico, resultado e fila de reconciliação.
-- Tudo atrás de eva.bank_payouts, desligada. Nenhum provedor é chamado aqui e nenhum agendador é ligado.
--
-- O que entra (só aditivo):
-- * public.eva_finance_payouts.reconcile_checked_at: rodízio da reconciliação, para uma ordem sem
--   resposta não prender as outras do lote.
-- * public.eva_bank_connection_resolve: conta de cobrança ativa da empresa no provedor. Devolve a
--   referência da conta e o NOME do segredo, nunca o valor; o valor segue só em
--   eva_billing_account_runtime_secret.
-- * public.eva_bank_connection_resolve_account: a mesma resposta, pela conta de cobrança exata. Só a
--   leitura pede conta suspensa, porque a cobrança viva dela continua sendo consultada.
-- * public.eva_billing_account_read_secret: o segredo da conta ativa ou suspensa, para essa leitura.
--   eva_billing_account_runtime_secret segue só com conta ativa: é ela que serve quem cobra.
-- * public.eva_bank_payout_scopes: contas de origem com trabalho no próprio ambiente. Empresa com mais
--   de uma conta ativa no provedor e no ambiente fica de fora, porque o executor não escolhe conta por
--   adivinhação.
-- * public.eva_bank_payout_claim: pega UMA ordem 'approved' com FOR UPDATE SKIP LOCKED e passa a
--   'processing'. Exige flag, conta de origem ativa, carteira aprovada ainda sendo a conta ativa da
--   pessoa no mesmo provedor e ambiente, chave de idempotência, saldo da ponte disponível, comissão
--   'earned' e nenhuma falha aberta da ponte. Trocar só a chave Pix não prende a ordem: a carteira é a
--   mesma. Ordem antiga sem chave continua no caminho manual. Ordem que não passa fica 'approved': nada
--   foi enviado.
-- * public.eva_bank_payout_outcome: grava 'paid', 'failed' ou 'uncertain' sob trava da linha. Não olha a
--   flag, porque o dinheiro já andou e o resultado precisa ficar guardado.
-- * public.eva_bank_payout_reconcile_list: 'processing' parado há mais de 15 minutos vira 'uncertain'
--   (o executor caiu e não se sabe se enviou), e devolve as incertas que ainda podem ser consultadas.
--   Olha empresa, provedor e ambiente, não a conta exata: a conta nova enxerga a ordem da antiga. Com
--   outra carteira a consulta não acha nada ou não bate, e a ordem nunca fecha sozinha.
-- * public.eva_bank_payout_expire_overdue: ordem aberta há 72 horas vira trava humana. Decide só pelo
--   relógio: não olha flag, conta nem conexão, e nada do banco é consultado. Roda ao fim de cada
--   execução do worker e também quando a Diretoria lista ou resolve, para valer sem agendador.
--
-- Trava humana sem estado novo: 'uncertain' com failure_code preenchido é ordem parada à espera de
-- pessoa. A reconciliação não a lista mais e eva_bank_payout_outcome não a altera.
-- 'uncertain' nunca volta para 'processing' por aqui: o executor não reenvia.
--
-- SECURITY DEFINER (justificativa): as RPCs leem private.eva_billing_accounts e o teste de flag, e gravam
-- em eva_finance_payouts, que não tem escrita por GRANT. GRANT só de service_role, search_path vazio e
-- nomes qualificados. Os gatilhos eva_bank_payout_guard e eva_bank_payout_outcome continuam valendo.
-- Rollback: forward-fix (desligar a flag; as ordens em andamento ficam como trilha).
begin;

alter table public.eva_finance_payouts
  add column if not exists reconcile_checked_at timestamptz;

create index eva_finance_payouts_bank_claim_idx
  on public.eva_finance_payouts(empresa_id, created_at)
  where status = 'approved' and idempotency_key is not null;
create index eva_finance_payouts_bank_open_idx
  on public.eva_finance_payouts(empresa_id, provider, reconcile_checked_at nulls first)
  where status in ('processing', 'uncertain');

create function public.eva_bank_connection_resolve(
  p_empresa_id uuid,
  p_provider text,
  p_environment text
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'billingAccountId', a.id,
    'accountRef', a.account_ref,
    'credentialSecretName', a.api_key_vault_name
  )
    from private.eva_billing_accounts a
   where a.empresa_id = p_empresa_id
     and a.gateway = p_provider
     and a.environment = p_environment
     and a.status = 'active';
$$;
revoke all on function public.eva_bank_connection_resolve(uuid, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_bank_connection_resolve(uuid, text, text) to service_role;

create function public.eva_bank_connection_resolve_account(
  p_billing_account_id uuid,
  p_provider text,
  p_environment text,
  p_allow_suspended boolean default false
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'billingAccountId', a.id,
    'empresaId', a.empresa_id,
    'accountRef', a.account_ref,
    'credentialSecretName', a.api_key_vault_name
  )
    from private.eva_billing_accounts a
   where a.id = p_billing_account_id
     and a.gateway = p_provider
     and a.environment = p_environment
     and (a.status = 'active' or (coalesce(p_allow_suspended, false) and a.status = 'suspended'));
$$;
revoke all on function public.eva_bank_connection_resolve_account(uuid, text, text, boolean)
  from public, anon, authenticated;
grant execute on function public.eva_bank_connection_resolve_account(uuid, text, text, boolean)
  to service_role;

-- Mesmo corpo de eva_billing_account_runtime_secret, aceitando conta suspensa.
create function public.eva_billing_account_read_secret(p_billing_account_id uuid, p_environment text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account private.eva_billing_accounts;
  v_secret text;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode = '42501';
  end if;
  select * into v_account from private.eva_billing_accounts where id = p_billing_account_id;
  if v_account.id is null then
    raise exception 'eva_billing_account_not_found' using errcode = 'P0002';
  end if;
  if v_account.status not in ('active', 'suspended') then
    raise exception 'eva_billing_account_not_active' using errcode = '55000';
  end if;
  if v_account.environment is distinct from p_environment then
    raise exception 'eva_billing_account_environment_mismatch' using errcode = '42501';
  end if;
  if to_regclass('vault.decrypted_secrets') is null then
    raise exception 'eva_billing_account_secret_missing' using errcode = '55000';
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1 limit 1'
    into v_secret using v_account.api_key_vault_name;
  if v_secret is null or v_secret = '' then
    raise exception 'eva_billing_account_secret_missing' using errcode = '55000';
  end if;
  return jsonb_build_object('billingAccountId', v_account.id, 'empresaId', v_account.empresa_id,
    'gateway', v_account.gateway, 'accountRef', v_account.account_ref, 'environment', v_account.environment,
    'apiKey', v_secret);
end;
$$;
revoke all on function public.eva_billing_account_read_secret(uuid, text)
  from public, anon, authenticated;
grant execute on function public.eva_billing_account_read_secret(uuid, text) to service_role;

-- A comissão ainda vale? Falha aberta da ponte pode esconder um cancelamento que não chegou ao saldo.
-- O cancelamento de contrato registra a falha pelo id do contrato, e não pelo da comissão.
create function private.eva_bank_settlement_payable(p_settlement_id uuid)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1
      from private.eva_sales_commission_settlements s
      left join private.eva_sales_commission_entitlements e on e.id = s.entitlement_id
     where s.id = p_settlement_id
       and s.status = 'earned'
       and s.reversed_at is null
       and not exists (
         select 1
           from private.eva_bank_bridge_failures f
          where f.resolved_at is null
            and (f.source_id = s.id or (f.action = 'contract_cancel' and f.source_id = e.contract_id))
       )
  );
$$;
revoke all on function private.eva_bank_settlement_payable(uuid)
  from public, anon, authenticated, service_role;

-- Marca pelo relógio; sem empresa, varre todas. A ordem sai da consulta e fica para uma pessoa.
create function private.eva_bank_payout_mark_overdue(p_empresa_id uuid)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  v_payout public.eva_finance_payouts;
  v_marked integer := 0;
begin
  for v_payout in
    update public.eva_finance_payouts p
       set status = 'uncertain',
           provider_status = coalesce(p.provider_status, 'STALE_PROCESSING'),
           failure_code = 'bank_review_timeout',
           failure_reason = 'O banco não deu resposta segura em 72 horas. Confira o extrato antes de decidir.',
           reconcile_checked_at = clock_timestamp(),
           updated_at = now()
     where (p_empresa_id is null or p.empresa_id = p_empresa_id)
       and p.status in ('processing', 'uncertain')
       and p.failure_code is null
       and p.idempotency_key is not null
       and coalesce(p.processing_started_at, p.created_at) < clock_timestamp() - interval '72 hours'
    returning p.*
  loop
    perform private.eva_finance_audit(
      v_payout.empresa_id, 'bank.payout_review_required', 'payout', v_payout.id,
      'Prazo de 72 horas vencido sem resposta segura do banco', null,
      jsonb_build_object('failureCode', v_payout.failure_code, 'providerStatus', v_payout.provider_status)
    );
    v_marked := v_marked + 1;
  end loop;
  return v_marked;
end;
$$;
revoke all on function private.eva_bank_payout_mark_overdue(uuid)
  from public, anon, authenticated, service_role;

create function public.eva_bank_payout_expire_overdue()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  return jsonb_build_object('marked', private.eva_bank_payout_mark_overdue(null));
end;
$$;
revoke all on function public.eva_bank_payout_expire_overdue() from public, anon, authenticated;
grant execute on function public.eva_bank_payout_expire_overdue() to service_role;

create function public.eva_bank_payout_scopes(p_provider text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'empresaId', a.empresa_id,
    'environment', a.environment,
    'sourceAccountId', a.id,
    'sourceWalletId', a.wallet_id
  ) order by a.created_at), '[]'::jsonb)
    from public.eva_bank_accounts a
   where a.owner_kind = 'empresa'
     and a.provider = p_provider
     and a.status = 'active'
     and a.wallet_id is not null
     and private.eva_bank_payouts_enabled(a.empresa_id)
     and not exists (
       select 1
         from public.eva_bank_accounts other
        where other.owner_kind = 'empresa'
          and other.empresa_id = a.empresa_id
          and other.provider = a.provider
          and other.environment = a.environment
          and other.status = 'active'
          and other.id <> a.id
     )
     and exists (
       select 1
         from public.eva_finance_payouts p
         left join public.eva_bank_accounts beneficiary on beneficiary.id = p.beneficiary_bank_account_id
         left join public.eva_bank_accounts source on source.id = p.source_bank_account_id
        where p.empresa_id = a.empresa_id
          and p.idempotency_key is not null
          and (
            (p.status = 'approved'
              and beneficiary.provider = a.provider
              and beneficiary.environment = a.environment)
            or (p.status in ('processing', 'uncertain')
              and p.failure_code is null
              and source.provider = a.provider
              and source.environment = a.environment)
          )
     );
$$;
revoke all on function public.eva_bank_payout_scopes(text) from public, anon, authenticated;
grant execute on function public.eva_bank_payout_scopes(text) to service_role;

create function public.eva_bank_payout_claim(p_source_account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source public.eva_bank_accounts;
  v_payout_id uuid;
  v_destination text;
  v_payout public.eva_finance_payouts;
begin
  select * into v_source
    from public.eva_bank_accounts a
   where a.id = p_source_account_id
     and a.owner_kind = 'empresa'
     and a.status = 'active'
     and a.wallet_id is not null
     for share;
  if v_source.id is null or not private.eva_bank_payouts_enabled(v_source.empresa_id) then
    return null;
  end if;
  if exists (
    select 1
      from public.eva_bank_accounts other
     where other.owner_kind = 'empresa'
       and other.empresa_id = v_source.empresa_id
       and other.provider = v_source.provider
       and other.environment = v_source.environment
       and other.status = 'active'
       and other.id <> v_source.id
  ) then
    return null;
  end if;

  -- b é a conta aprovada e current a conta de hoje: só paga se a carteira aprovada segue sendo a dela.
  select p.id, b.wallet_id into v_payout_id, v_destination
    from public.eva_finance_payouts p
    join public.eva_finance_wallet_entries w
      on w.id = p.wallet_entry_id
     and w.status = 'available'
     and w.source_settlement_id is not null
    join public.eva_bank_accounts b
      on b.id = p.beneficiary_bank_account_id
     and b.owner_kind = 'person'
     and b.user_id = p.beneficiary_user_id
    join public.eva_bank_accounts current_account
      on current_account.owner_kind = 'person'
     and current_account.user_id = p.beneficiary_user_id
     and current_account.status = 'active'
     and current_account.provider = v_source.provider
     and current_account.environment = v_source.environment
     and current_account.wallet_id = b.wallet_id
     and current_account.wallet_id <> v_source.wallet_id
   where p.empresa_id = v_source.empresa_id
     and p.status = 'approved'
     and p.idempotency_key is not null
     and private.eva_bank_settlement_payable(w.source_settlement_id)
   order by p.created_at, p.id
   limit 1
     for update of p skip locked;
  if v_payout_id is null then
    return null;
  end if;

  update public.eva_finance_payouts
     set status = 'processing',
         provider = v_source.provider,
         source_bank_account_id = v_source.id,
         processing_started_at = clock_timestamp(),
         updated_at = now()
   where id = v_payout_id
  returning * into v_payout;

  perform private.eva_finance_audit(
    v_payout.empresa_id, 'bank.payout_processing', 'payout', v_payout.id,
    'Ordem aprovada entrou em envio pelo banco', null,
    jsonb_build_object('provider', v_source.provider, 'sourceAccountId', v_source.id)
  );
  return jsonb_build_object(
    'payoutId', v_payout.id,
    'idempotencyKey', v_payout.idempotency_key,
    'amountCents', v_payout.amount_cents::text,
    'destinationWalletId', v_destination,
    'processingStartedAt', v_payout.processing_started_at
  );
end;
$$;
revoke all on function public.eva_bank_payout_claim(uuid) from public, anon, authenticated;
grant execute on function public.eva_bank_payout_claim(uuid) to service_role;

create function public.eva_bank_payout_outcome(
  p_payout_id uuid,
  p_expected_status text,
  p_status text,
  p_provider_payout_id text,
  p_provider_status text,
  p_failure_code text,
  p_failure_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_payout public.eva_finance_payouts;
begin
  if p_expected_status is null or p_expected_status not in ('processing', 'uncertain') then
    raise exception 'bank_payout_expected_status_invalid' using errcode = '22023';
  end if;
  if p_status is null or p_status not in ('paid', 'failed', 'uncertain') then
    raise exception 'bank_payout_outcome_invalid' using errcode = '22023';
  end if;
  -- Sem id do banco não existe prova de pagamento; 'failed' sempre diz o motivo.
  if (p_status = 'paid' and p_provider_payout_id is null)
     or (p_status = 'failed' and p_failure_code is null) then
    raise exception 'bank_payout_outcome_incomplete' using errcode = '22023';
  end if;

  select * into v_payout from public.eva_finance_payouts p where p.id = p_payout_id for update;
  if v_payout.id is null then
    raise exception 'bank_payout_not_found' using errcode = 'P0002';
  end if;
  -- Outro executor já mudou a ordem, ou ela está travada à espera de pessoa.
  if v_payout.status <> p_expected_status or v_payout.failure_code is not null then
    return jsonb_build_object('recorded', false, 'status', v_payout.status);
  end if;

  update public.eva_finance_payouts
     set status = p_status,
         provider_payout_id = coalesce(p_provider_payout_id, provider_payout_id),
         provider_status = p_provider_status,
         failure_code = p_failure_code,
         failure_reason = p_failure_reason,
         settled_at = case when p_status in ('paid', 'failed') then clock_timestamp() end,
         reconcile_checked_at = clock_timestamp(),
         updated_at = now()
   where id = v_payout.id;

  -- Nova consulta sem resposta não é evento: a trilha fica só com as mudanças.
  if v_payout.status <> p_status or p_failure_code is not null then
    perform private.eva_finance_audit(
      v_payout.empresa_id,
      case
        when p_status = 'uncertain' and p_failure_code is not null then 'bank.payout_review_required'
        else 'bank.payout_' || p_status
      end,
      'payout', v_payout.id, 'Resultado do envio pelo banco', null,
      jsonb_strip_nulls(jsonb_build_object(
        'from', v_payout.status,
        'providerStatus', p_provider_status,
        'failureCode', p_failure_code
      ))
    );
  end if;
  return jsonb_build_object('recorded', true, 'status', p_status);
end;
$$;
revoke all on function public.eva_bank_payout_outcome(uuid, text, text, text, text, text, text)
  from public, anon, authenticated;
grant execute on function public.eva_bank_payout_outcome(uuid, text, text, text, text, text, text)
  to service_role;

create function public.eva_bank_payout_reconcile_list(p_source_account_id uuid, p_limit integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_source public.eva_bank_accounts;
  v_payout public.eva_finance_payouts;
  v_orders jsonb;
begin
  select * into v_source
    from public.eva_bank_accounts a
   where a.id = p_source_account_id
     and a.owner_kind = 'empresa';
  if v_source.id is null or not private.eva_bank_payouts_enabled(v_source.empresa_id) then
    return '[]'::jsonb;
  end if;

  -- 15 minutos passam de longe a duração máxima de um executor vivo.
  for v_payout in
    update public.eva_finance_payouts p
       set status = 'uncertain',
           provider_status = 'STALE_PROCESSING',
           updated_at = now()
     where p.empresa_id = v_source.empresa_id
       and p.provider = v_source.provider
       and p.status = 'processing'
       and p.processing_started_at < clock_timestamp() - interval '15 minutes'
       and exists (
         select 1
           from public.eva_bank_accounts source
          where source.id = p.source_bank_account_id
            and source.environment = v_source.environment
       )
    returning p.*
  loop
    perform private.eva_finance_audit(
      v_payout.empresa_id, 'bank.payout_uncertain', 'payout', v_payout.id,
      'Envio sem resultado gravado; só a consulta ao banco resolve', null,
      jsonb_build_object('from', 'processing', 'providerStatus', 'STALE_PROCESSING')
    );
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object(
    'payoutId', o.id,
    'idempotencyKey', o.idempotency_key,
    'amountCents', o.amount_cents::text,
    'providerPayoutId', o.provider_payout_id,
    'processingStartedAt', o.processing_started_at
  ) order by o.reconcile_checked_at nulls first, o.processing_started_at), '[]'::jsonb)
    into v_orders
    from (
      select p.*
        from public.eva_finance_payouts p
       where p.empresa_id = v_source.empresa_id
         and p.provider = v_source.provider
         and p.status = 'uncertain'
         and p.failure_code is null
         and p.idempotency_key is not null
         and exists (
           select 1
             from public.eva_bank_accounts source
            where source.id = p.source_bank_account_id
              and source.environment = v_source.environment
         )
       order by p.reconcile_checked_at nulls first, p.processing_started_at
       limit least(greatest(coalesce(p_limit, 1), 1), 25)
    ) o;
  return v_orders;
end;
$$;
revoke all on function public.eva_bank_payout_reconcile_list(uuid, integer)
  from public, anon, authenticated;
grant execute on function public.eva_bank_payout_reconcile_list(uuid, integer) to service_role;

comment on column public.eva_finance_payouts.reconcile_checked_at is
  'Última consulta ao banco de uma ordem em aberto. Faz o rodízio da reconciliação.';

commit;
