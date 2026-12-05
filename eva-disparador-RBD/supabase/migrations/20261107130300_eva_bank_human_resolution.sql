-- Saída humana para o que a execução bancária e a cobrança deixam parado. Depende de 20261107130100 e
-- 20261107130200. Nada aqui olha flag: desligar eva.bank_payouts ou eva.gateway_charge_sync não pode
-- esconder item aberto de quem decide. Nenhum provedor é chamado e nada é reenviado.
--
-- O que entra (só aditivo):
-- * public.eva_payout_attention_list: para a Diretoria, ordens 'uncertain' com failure_code (travadas
--   à espera de pessoa), ordens 'approved' que o executor não pega, com o motivo, e ordens 'failed' de
--   comissão que continua devida e sem ordem viva. Antes de ler, marca as ordens vencidas por tempo.
--   Ordem sem chave de idempotência segue o caminho manual e fica de fora.
-- * public.eva_payout_resolve: depois de conferir o extrato, a Diretoria fecha a ordem travada como
--   'paid' ou 'failed', com motivo e auditoria. Nunca volta para 'processing', e ninguém resolve a
--   própria ordem, como em eva_finance_review_payout. 'paid' não troca o id gravado. 'failed' de ordem
--   que o banco ainda pode concluir (com id, ou sem recusa firme) exige confirmação explícita e deixa
--   bank_key_open_until preenchida.
-- * public.eva_payout_reopen: a Diretoria abre ordem nova, outra linha e outra chave, para uma ordem
--   'failed' ou 'approved' parada. A nova nasce 'requested' e precisa de aprovação, que fotografa a
--   conta de hoje. Com bank_key_open_until preenchida, só depois do prazo e com confirmação; até lá o
--   guard de eva_finance_payouts recusa ordem nova desse saldo por qualquer caminho.
-- * public.eva_bank_person_wallet_set: a Diretoria registra a carteira da pessoa e ativa a conta, porque
--   a abertura pela API ainda não existe. Não troca carteira de quem tem ordem em andamento.
-- * public.eva_gateway_charge_review_list e public.eva_gateway_charge_review_resolve: a cobrança em
--   REVIEW sai para OPEN, com id externo, ou FAILED. A referência continua gasta: eva_gateway_charge_reserve
--   só autoriza envio em linha nova, e OPEN apenas volta para a consulta.
--
-- O efeito do resultado continua nos gatilhos da tabela, os mesmos do executor:
-- * eva_bank_payout_guard valida a transição; valor, destino e chave não mudam.
-- * 'paid' baixa o saldo, realiza o abatimento e, se a comissão foi cancelada durante o envio, abre o
--   débito do vendedor. Exige id do banco, a prova que eva_bank_payout_outcome também exige.
-- * 'failed' com a comissão cancelada durante o envio desfaz tudo: saldo 'reversed', razão da franquia
--   com commission_reversal e abatimento 'released'.
-- * 'failed' com a comissão viva devolve o saldo ao vendedor: a ordem deixa de contar como pedida e o
--   saldo segue 'available'. O adiantamento no razão fica, porque a comissão continua devida. O
--   abatimento segue 'reserved' na mesma comissão de propósito: soltá-lo faria a nova ordem sair pelo
--   valor cheio. A nova ordem é outra linha, com outra chave, aberta por eva_payout_reopen.
--
-- O diário de movimentos não muda: sem resultado guardado, a chave continua gasta.
--
-- SECURITY DEFINER (justificativa): authenticated não tem USAGE em private nem escrita nas tabelas.
-- search_path vazio, nomes qualificados e GRANT só de authenticated; cada função confere auth.uid() e
-- private.eva_finance_is_c_level na empresa da linha antes de ler ou gravar.
-- Rollback: forward-fix (desligar as flags; ordens e cobranças resolvidas ficam como trilha).
begin;

-- O banco ainda pode concluir esta chave? Só recusa firme, ou o que nem foi enviado, diz que não.
create function private.eva_bank_key_may_complete(p_provider_payout_id text, p_provider_status text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select p_provider_payout_id is not null
      or coalesce(p_provider_status, '') not in ('REJECTED', 'NOT_SENT');
$$;
revoke all on function private.eva_bank_key_may_complete(text, text)
  from public, anon, authenticated, service_role;

-- Por que eva_bank_payout_claim não pega esta ordem aprovada. Null: nada a prende do lado da conta.
create function private.eva_bank_payout_parked_reason(p_payout public.eva_finance_payouts)
returns text
language plpgsql
stable
set search_path = ''
as $$
declare
  v_wallet public.eva_finance_wallet_entries;
  v_approved public.eva_bank_accounts;
  v_current public.eva_bank_accounts;
begin
  select * into v_wallet from public.eva_finance_wallet_entries w where w.id = p_payout.wallet_entry_id;
  if v_wallet.id is null or v_wallet.status <> 'available' or v_wallet.source_settlement_id is null
     or not private.eva_bank_settlement_payable(v_wallet.source_settlement_id) then
    return 'commission_on_hold';
  end if;

  select * into v_approved
    from public.eva_bank_accounts a
   where a.id = p_payout.beneficiary_bank_account_id
     and a.owner_kind = 'person'
     and a.user_id = p_payout.beneficiary_user_id;
  if v_approved.id is null then
    return 'account_missing';
  end if;

  select * into v_current
    from public.eva_bank_accounts a
   where a.owner_kind = 'person'
     and a.user_id = p_payout.beneficiary_user_id
     and a.status in ('pending_validation', 'active', 'blocked');
  if v_current.status is distinct from 'active'
     or v_approved.wallet_id is null
     or v_current.wallet_id is distinct from v_approved.wallet_id then
    return case v_approved.status
      when 'pending_validation' then 'account_pending'
      when 'blocked' then 'account_blocked'
      when 'replaced' then 'account_replaced'
      when 'closed' then 'account_closed'
      else 'account_without_wallet'
    end;
  end if;

  if not exists (
    select 1
      from public.eva_bank_accounts source
     where source.owner_kind = 'empresa'
       and source.empresa_id = p_payout.empresa_id
       and source.status = 'active'
       and source.provider = v_current.provider
       and source.environment = v_current.environment
       and source.wallet_id <> v_current.wallet_id
  ) then
    return 'account_environment_mismatch';
  end if;
  return null;
end;
$$;
revoke all on function private.eva_bank_payout_parked_reason(public.eva_finance_payouts)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê as contas, marca as ordens vencidas e usa funções de private;
-- só a Diretoria da empresa passa. Não é STABLE porque a marcação por tempo grava.
create function public.eva_payout_attention_list(p_empresa_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_stuck jsonb;
  v_parked jsonb;
  v_failed jsonb;
  v_sources jsonb;
begin
  if v_user is null or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'payout_forbidden' using errcode = '42501';
  end if;
  perform private.eva_bank_payout_mark_overdue(p_empresa_id);

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'beneficiaryName', coalesce(p.beneficiary_name, 'Beneficiário'),
      'amountCents', p.amount_cents,
      'kind', coalesce(w.entry_kind, 'commission'),
      'createdAt', p.created_at,
      'failureCode', p.failure_code,
      'failureReason', p.failure_reason,
      'providerPayoutId', p.provider_payout_id,
      'providerStatus', p.provider_status,
      'failedNeedsConfirmation', private.eva_bank_key_may_complete(p.provider_payout_id, p.provider_status),
      'idempotencyKey', p.idempotency_key,
      'ownPayout', p.beneficiary_user_id = v_user
    ) order by p.created_at, p.id), '[]'::jsonb)
    into v_stuck
    from public.eva_finance_payouts p
    left join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
   where p.empresa_id = p_empresa_id
     and p.status = 'uncertain'
     and p.failure_code is not null;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'beneficiaryName', coalesce(p.beneficiary_name, 'Beneficiário'),
      'amountCents', p.amount_cents,
      'kind', coalesce(w.entry_kind, 'commission'),
      'createdAt', p.created_at,
      'beneficiaryUserId', p.beneficiary_user_id,
      'ownPayout', p.beneficiary_user_id = v_user,
      'parkedReason', p.parked_reason
    ) order by p.created_at, p.id), '[]'::jsonb)
    into v_parked
    from (
      select o.*, private.eva_bank_payout_parked_reason(o) as parked_reason
        from public.eva_finance_payouts o
       where o.empresa_id = p_empresa_id
         and o.status = 'approved'
         and o.idempotency_key is not null
    ) p
    left join public.eva_finance_wallet_entries w on w.id = p.wallet_entry_id
   where p.parked_reason is not null;

  -- Só a última falha de cada saldo, e só enquanto a comissão vale e não há ordem viva.
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'beneficiaryName', coalesce(p.beneficiary_name, 'Beneficiário'),
      'amountCents', p.amount_cents,
      'kind', w.entry_kind,
      'createdAt', p.created_at,
      'failureCode', p.failure_code,
      'failureReason', p.failure_reason,
      'providerPayoutId', p.provider_payout_id,
      'providerStatus', p.provider_status,
      'keyOpenUntil', p.bank_key_open_until,
      'ownPayout', p.beneficiary_user_id = v_user
    ) order by p.created_at, p.id), '[]'::jsonb)
    into v_failed
    from public.eva_finance_payouts p
    join public.eva_finance_wallet_entries w
      on w.id = p.wallet_entry_id
     and w.status = 'available'
     and w.source_settlement_id is not null
   where p.empresa_id = p_empresa_id
     and p.status = 'failed'
     and p.idempotency_key is not null
     and private.eva_bank_settlement_payable(w.source_settlement_id)
     and not exists (
       select 1
         from public.eva_finance_payouts other
        where other.wallet_entry_id = p.wallet_entry_id
          and other.id <> p.id
          and (
            other.status in ('requested', 'approved', 'processing', 'uncertain', 'paid')
            or (other.status = 'failed' and other.created_at > p.created_at)
          )
     );

  select coalesce(jsonb_agg(jsonb_build_object(
      'provider', a.provider,
      'environment', a.environment
    ) order by a.environment, a.provider), '[]'::jsonb)
    into v_sources
    from public.eva_bank_accounts a
   where a.owner_kind = 'empresa'
     and a.empresa_id = p_empresa_id
     and a.status = 'active';

  return jsonb_build_object(
    'stuck', v_stuck,
    'parked', v_parked,
    'failed', v_failed,
    'sourceAccounts', v_sources,
    'enabled', private.eva_bank_payouts_enabled(p_empresa_id)
  );
end;
$$;
revoke all on function public.eva_payout_attention_list(uuid) from public, anon;
grant execute on function public.eva_payout_attention_list(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): grava em eva_finance_payouts, sem escrita por GRANT, e usa funções
-- de private; só a Diretoria da empresa da ordem passa, e nunca o próprio beneficiário.
create function public.eva_payout_resolve(
  p_payout_id uuid,
  p_resolution text,
  p_reason text,
  p_provider_payout_id text default null,
  p_confirm_bank_outcome boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_empresa_id uuid;
  v_payout public.eva_finance_payouts;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_provider_id text := nullif(btrim(coalesce(p_provider_payout_id, '')), '');
  v_key_open boolean := false;
begin
  select p.empresa_id into v_empresa_id from public.eva_finance_payouts p where p.id = p_payout_id;
  if v_user is null or v_empresa_id is null or not private.eva_finance_is_c_level(v_empresa_id) then
    raise exception 'payout_forbidden' using errcode = '42501';
  end if;
  -- Não olha a flag: desligar não pode deixar dinheiro travado sem saída.
  if p_resolution is null or p_resolution not in ('paid', 'failed') then
    raise exception 'payout_resolution_invalid' using errcode = '22023';
  end if;
  if char_length(v_reason) not between 5 and 500 then
    raise exception 'payout_reason_required' using errcode = '22023';
  end if;

  -- A ordem vencida por tempo entra na trava aqui também, sem depender de a lista ter sido lida.
  perform private.eva_bank_payout_mark_overdue(v_empresa_id);

  -- A trava vem antes da conferência do estado: de duas pessoas ao mesmo tempo, só uma resolve.
  select * into v_payout from public.eva_finance_payouts p where p.id = p_payout_id for update;
  if v_payout.beneficiary_user_id = v_user then
    raise exception 'payout_self_resolution_forbidden' using errcode = '42501';
  end if;
  if v_payout.status <> 'uncertain' or v_payout.failure_code is null then
    raise exception 'payout_not_stuck' using errcode = '55000';
  end if;

  if p_resolution = 'paid' then
    v_provider_id := coalesce(v_provider_id, v_payout.provider_payout_id);
    if v_provider_id is null or v_provider_id !~ '^[^[:space:][:cntrl:]]{1,255}$' then
      raise exception 'payout_provider_id_required' using errcode = '22023';
    end if;
    -- O id gravado veio do banco: a conferência confirma a ordem, não troca qual lançamento ela é.
    if v_payout.provider_payout_id is not null and v_payout.provider_payout_id <> v_provider_id then
      raise exception 'payout_provider_id_mismatch' using errcode = '22023';
    end if;
    -- Um lançamento do extrato prova uma ordem só.
    if exists (
      select 1
        from public.eva_finance_payouts other
       where other.provider = v_payout.provider
         and other.provider_payout_id = v_provider_id
         and other.id <> v_payout.id
    ) then
      raise exception 'payout_provider_id_in_use' using errcode = '23505';
    end if;
  else
    v_provider_id := v_payout.provider_payout_id;
    -- Fechar como falha o que o banco ainda pode concluir é o caminho do pagamento em dobro.
    v_key_open := private.eva_bank_key_may_complete(v_payout.provider_payout_id, v_payout.provider_status);
    if v_key_open and not coalesce(p_confirm_bank_outcome, false) then
      raise exception 'payout_bank_confirmation_required' using errcode = '55000';
    end if;
  end if;

  -- Na falha, o último status do banco fica: a tela mostra, e é ele que justifica a espera.
  update public.eva_finance_payouts
     set status = p_resolution,
         provider_payout_id = v_provider_id,
         provider_status = case when p_resolution = 'paid' then 'HUMAN_RESOLVED' else provider_status end,
         failure_code = case when p_resolution = 'failed' then failure_code end,
         failure_reason = case when p_resolution = 'failed' then v_reason end,
         bank_key_open_until = case
           when v_key_open then greatest(
             clock_timestamp(),
             coalesce(processing_started_at, created_at) + interval '72 hours'
           )
         end,
         settled_at = clock_timestamp(),
         reconcile_checked_at = clock_timestamp(),
         reviewed_at = now(),
         reviewed_by = v_user,
         updated_at = now()
   where id = v_payout.id;

  perform private.eva_finance_audit(
    v_payout.empresa_id, 'bank.payout_human_resolved', 'payout', v_payout.id, v_reason,
    jsonb_strip_nulls(jsonb_build_object(
      'status', v_payout.status,
      'failureCode', v_payout.failure_code,
      'failureReason', v_payout.failure_reason,
      'providerPayoutId', v_payout.provider_payout_id,
      'providerStatus', v_payout.provider_status
    )),
    jsonb_strip_nulls(jsonb_build_object(
      'status', p_resolution,
      'providerPayoutId', v_provider_id,
      'bankOutcomeConfirmed', v_key_open,
      'resent', false,
      'externalEffects', false
    ))
  );
  return jsonb_build_object('id', v_payout.id, 'status', p_resolution, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_payout_resolve(uuid, text, text, text, boolean) from public, anon;
grant execute on function public.eva_payout_resolve(uuid, text, text, text, boolean) to authenticated;

-- SECURITY DEFINER (justificativa): cancela e cria linha em eva_finance_payouts, sem escrita por GRANT,
-- e usa funções de private; só a Diretoria da empresa da ordem passa, e nunca o próprio beneficiário.
create function public.eva_payout_reopen(
  p_payout_id uuid,
  p_reason text,
  p_confirm_old_key_closed boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_empresa_id uuid;
  v_wallet_id uuid;
  v_payout public.eva_finance_payouts;
  v_wallet public.eva_finance_wallet_entries;
  v_new public.eva_finance_payouts;
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  select p.empresa_id, p.wallet_entry_id into v_empresa_id, v_wallet_id
    from public.eva_finance_payouts p
   where p.id = p_payout_id;
  if v_user is null or v_empresa_id is null or not private.eva_finance_is_c_level(v_empresa_id) then
    raise exception 'payout_forbidden' using errcode = '42501';
  end if;
  if char_length(v_reason) not between 5 and 500 then
    raise exception 'payout_reason_required' using errcode = '22023';
  end if;

  -- Saldo antes da ordem: a mesma ordem de eva_bank_settlement_reverse, sem espera cruzada.
  select * into v_wallet from public.eva_finance_wallet_entries w where w.id = v_wallet_id for update;
  select * into v_payout from public.eva_finance_payouts p where p.id = p_payout_id for update;
  if v_payout.beneficiary_user_id = v_user then
    raise exception 'payout_self_resolution_forbidden' using errcode = '42501';
  end if;
  if v_payout.idempotency_key is null or v_payout.status not in ('approved', 'failed') then
    raise exception 'payout_not_reopenable' using errcode = '55000';
  end if;
  if v_wallet.id is null or v_wallet.status <> 'available' or v_wallet.source_settlement_id is null
     or not private.eva_bank_settlement_payable(v_wallet.source_settlement_id) then
    raise exception 'payout_commission_not_payable' using errcode = '55000';
  end if;

  if v_payout.status = 'approved' then
    -- Ordem que o executor ainda pode pegar não volta: ela sai sozinha.
    if private.eva_bank_payout_parked_reason(v_payout) is null then
      raise exception 'payout_not_parked' using errcode = '55000';
    end if;
    update public.eva_finance_payouts
       set status = 'cancelled',
           rejection_reason = v_reason,
           reviewed_at = now(),
           reviewed_by = v_user,
           updated_at = now()
     where id = v_payout.id;
  else
    if exists (
      select 1
        from public.eva_finance_payouts other
       where other.wallet_entry_id = v_payout.wallet_entry_id
         and other.status in ('requested', 'approved', 'processing', 'uncertain', 'paid')
    ) then
      raise exception 'payout_already_reopened' using errcode = '55000';
    end if;
    if v_payout.bank_key_open_until is not null then
      if v_payout.bank_key_open_until > clock_timestamp() then
        raise exception 'payout_old_key_open' using errcode = '55000';
      end if;
      if not coalesce(p_confirm_old_key_closed, false) then
        raise exception 'payout_old_key_confirmation_required' using errcode = '55000';
      end if;
      update public.eva_finance_payouts
         set bank_key_open_until = null, updated_at = now()
       where id = v_payout.id;
    end if;
  end if;

  -- O guard recalcula o líquido e dá a chave nova, ligada à própria linha.
  insert into public.eva_finance_payouts(
    empresa_id, beneficiary_user_id, amount_cents, status, justification, wallet_entry_id, quorum_required
  ) values (
    v_payout.empresa_id, v_payout.beneficiary_user_id, v_payout.amount_cents, 'requested', v_reason,
    v_payout.wallet_entry_id, v_payout.quorum_required
  )
  returning * into v_new;

  perform private.eva_finance_audit(
    v_payout.empresa_id, 'bank.payout_reopened', 'payout', v_payout.id, v_reason,
    jsonb_strip_nulls(jsonb_build_object(
      'status', v_payout.status,
      'idempotencyKey', v_payout.idempotency_key,
      'providerPayoutId', v_payout.provider_payout_id,
      'providerStatus', v_payout.provider_status,
      'bankKeyOpenUntil', v_payout.bank_key_open_until
    )),
    jsonb_build_object('newPayoutId', v_new.id, 'amountCents', v_new.amount_cents, 'externalEffects', false)
  );
  return jsonb_build_object('id', v_new.id, 'status', v_new.status, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_payout_reopen(uuid, text, boolean) from public, anon;
grant execute on function public.eva_payout_reopen(uuid, text, boolean) to authenticated;

-- SECURITY DEFINER (justificativa): grava em eva_bank_accounts e na trilha em private, sem escrita por
-- GRANT; só a Diretoria da empresa passa, para pessoa daquela empresa e nunca para si mesma.
create function public.eva_bank_person_wallet_set(
  p_empresa_id uuid,
  p_user_id uuid,
  p_provider text,
  p_environment text,
  p_wallet_id text,
  p_reason text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := auth.uid();
  v_current public.eva_bank_accounts;
  v_provider text := btrim(coalesce(p_provider, ''));
  v_wallet text := btrim(coalesce(p_wallet_id, ''));
  v_reason text := btrim(coalesce(p_reason, ''));
begin
  if v_actor is null or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'bank_wallet_forbidden' using errcode = '42501';
  end if;
  if p_user_id is null or p_user_id = v_actor then
    raise exception 'bank_wallet_self_forbidden' using errcode = '42501';
  end if;
  -- Ex-vendedor com ordem aberta continua precisando receber.
  if not exists (
       select 1 from public.crm_empresa_members m
        where m.empresa_id = p_empresa_id and m.user_id = p_user_id
     ) and not exists (
       select 1 from public.eva_finance_payouts p
        where p.empresa_id = p_empresa_id and p.beneficiary_user_id = p_user_id
     ) then
    raise exception 'bank_wallet_forbidden' using errcode = '42501';
  end if;
  if v_provider !~ '^[a-z][a-z0-9_]{1,30}$'
     or p_environment is null or p_environment not in ('sandbox', 'production')
     or v_wallet !~ '^[^[:space:][:cntrl:]]{1,255}$' then
    raise exception 'bank_wallet_invalid' using errcode = '22023';
  end if;
  if char_length(v_reason) not between 5 and 500 then
    raise exception 'bank_wallet_reason_required' using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(hashtextextended('eva_bank_person:' || p_user_id::text, 0));
  select * into v_current
    from public.eva_bank_accounts a
   where a.owner_kind = 'person'
     and a.user_id = p_user_id
     and a.status in ('pending_validation', 'active', 'blocked')
   for update;
  if v_current.id is null then
    raise exception 'bank_account_required' using errcode = 'P0001';
  end if;
  if v_current.status = 'blocked' then
    raise exception 'bank_account_blocked' using errcode = '55000';
  end if;

  if exists (
    select 1
      from public.eva_bank_accounts other
     where other.provider = v_provider
       and other.environment = p_environment
       and other.wallet_id = v_wallet
       and other.id <> v_current.id
       and (other.owner_kind = 'empresa' or other.status in ('pending_validation', 'active', 'blocked'))
  ) then
    raise exception 'bank_wallet_in_use' using errcode = '23505';
  end if;

  -- Ordem aprovada paga a carteira aprovada. Trocar a carteira debaixo dela seria redirecionar.
  if v_current.wallet_id is not null
     and (v_current.wallet_id, v_current.provider, v_current.environment)
         is distinct from (v_wallet, v_provider, p_environment)
     and exists (
       select 1
         from public.eva_finance_payouts p
        where p.beneficiary_user_id = p_user_id
          and p.status in ('approved', 'processing', 'uncertain')
     ) then
    raise exception 'bank_wallet_has_open_orders' using errcode = '55000';
  end if;

  update public.eva_bank_accounts
     set provider = v_provider,
         environment = p_environment,
         wallet_id = v_wallet,
         status = 'active',
         updated_at = now()
   where id = v_current.id;
  insert into private.eva_bank_account_events(bank_account_id, event_type, metadata, actor_user_id)
  values (
    v_current.id, 'person.wallet_registered',
    jsonb_strip_nulls(jsonb_build_object(
      'provider', v_provider,
      'environment', p_environment,
      'walletId', v_wallet,
      'previousWalletId', v_current.wallet_id,
      'previousStatus', v_current.status
    )),
    v_actor
  );
  perform private.eva_finance_audit(
    p_empresa_id, 'bank.person_wallet_registered', 'bank_account', v_current.id, v_reason,
    jsonb_strip_nulls(jsonb_build_object(
      'status', v_current.status,
      'provider', v_current.provider,
      'environment', v_current.environment,
      'walletId', v_current.wallet_id
    )),
    jsonb_build_object(
      'status', 'active', 'provider', v_provider, 'environment', p_environment, 'walletId', v_wallet,
      'externalEffects', false
    )
  );
  return jsonb_build_object('id', v_current.id, 'status', 'active', 'externalEffects', false);
end;
$$;
revoke all on function public.eva_bank_person_wallet_set(uuid, uuid, text, text, text, text)
  from public, anon;
grant execute on function public.eva_bank_person_wallet_set(uuid, uuid, text, text, text, text)
  to authenticated;

-- SECURITY DEFINER (justificativa): a cobrança fica em private, fora do alcance da API; só a Diretoria
-- da empresa lê, e a resposta não traz dado do pagador nem link de pagamento.
create function public.eva_gateway_charge_review_list(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_items jsonb;
begin
  if auth.uid() is null or not private.eva_finance_is_c_level(p_empresa_id) then
    raise exception 'gateway_charge_forbidden' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', g.id,
      'amountCents', g.amount_cents,
      'dueDate', g.due_date,
      'method', g.method,
      'reviewReason', g.review_reason,
      'externalReference', g.external_reference,
      'externalChargeId', g.external_charge_id,
      'createdAt', g.created_at
    ) order by g.created_at, g.id), '[]'::jsonb)
    into v_items
    from private.eva_gateway_charges g
   where g.empresa_id = p_empresa_id
     and g.status = 'REVIEW';
  return jsonb_build_object(
    'items', v_items,
    'enabled', coalesce(private.eva_patient_plan_flag(p_empresa_id, 'eva.gateway_charge_sync'), false)
  );
end;
$$;
revoke all on function public.eva_gateway_charge_review_list(uuid) from public, anon;
grant execute on function public.eva_gateway_charge_review_list(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): grava em private e fecha o alerta da cobrança; só a Diretoria da
-- empresa da cobrança passa.
create function public.eva_gateway_charge_review_resolve(
  p_charge_id uuid,
  p_resolution text,
  p_reason text,
  p_external_charge_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa_id uuid;
  c private.eva_gateway_charges;
  v_reason text := btrim(coalesce(p_reason, ''));
  v_external_id text := nullif(btrim(coalesce(p_external_charge_id, '')), '');
begin
  select g.empresa_id into v_empresa_id from private.eva_gateway_charges g where g.id = p_charge_id;
  if auth.uid() is null or v_empresa_id is null or not private.eva_finance_is_c_level(v_empresa_id) then
    raise exception 'gateway_charge_forbidden' using errcode = '42501';
  end if;
  -- Não olha a flag: desligar não pode deixar cobrança presa em conferência.
  if p_resolution is null or p_resolution not in ('OPEN', 'FAILED') then
    raise exception 'gateway_charge_resolution_invalid' using errcode = '22023';
  end if;
  if char_length(v_reason) not between 5 and 500 then
    raise exception 'gateway_charge_reason_required' using errcode = '22023';
  end if;

  select * into c from private.eva_gateway_charges g where g.id = p_charge_id for update;
  if c.status <> 'REVIEW' then
    raise exception 'gateway_charge_not_in_review' using errcode = '55000';
  end if;

  if p_resolution = 'OPEN' then
    v_external_id := coalesce(v_external_id, c.external_charge_id);
    if v_external_id is null or v_external_id !~ '^[^[:space:][:cntrl:]]{1,255}$' then
      raise exception 'gateway_charge_external_id_required' using errcode = '22023';
    end if;
    -- O id gravado veio do provedor: a conferência confirma a cobrança, não troca qual ela é.
    if c.external_charge_id is not null and c.external_charge_id <> v_external_id then
      raise exception 'gateway_charge_external_id_mismatch' using errcode = '22023';
    end if;
    if exists (
      select 1
        from private.eva_gateway_charges other
       where other.billing_account_id = c.billing_account_id
         and other.external_charge_id = v_external_id
         and other.id <> c.id
    ) then
      raise exception 'gateway_charge_external_id_in_use' using errcode = '23505';
    end if;
  else
    v_external_id := c.external_charge_id;
  end if;

  update private.eva_gateway_charges
     set status = p_resolution,
         external_charge_id = v_external_id,
         review_reason = null,
         next_sync_at = case when p_resolution = 'OPEN' then now() + interval '1 minute' end,
         sync_failures = 0,
         last_sync_error = null,
         updated_at = now()
   where id = c.id;

  -- O índice único inclui o status: um alerta já resolvido daria conflito na segunda conferência.
  if exists (
    select 1
      from public.eva_data_quality_issues i
     where i.empresa_id = c.empresa_id
       and i.entity_type = 'finance.gateway_charge'
       and i.entity_id = c.id
       and i.issue_code = 'cobranca_travada'
       and i.status = 'OPEN'
  ) then
    delete from public.eva_data_quality_issues i
     where i.empresa_id = c.empresa_id
       and i.entity_type = 'finance.gateway_charge'
       and i.entity_id = c.id
       and i.issue_code = 'cobranca_travada'
       and i.status = 'RESOLVED';
    update public.eva_data_quality_issues i
       set status = 'RESOLVED', resolved_at = now()
     where i.empresa_id = c.empresa_id
       and i.entity_type = 'finance.gateway_charge'
       and i.entity_id = c.id
       and i.issue_code = 'cobranca_travada'
       and i.status = 'OPEN';
  end if;

  perform private.eva_finance_audit(
    c.empresa_id, 'gateway.charge_human_resolved', 'gateway_charge', c.id, v_reason,
    jsonb_strip_nulls(jsonb_build_object(
      'status', c.status,
      'reviewReason', c.review_reason,
      'externalChargeId', c.external_charge_id
    )),
    jsonb_strip_nulls(jsonb_build_object(
      'status', p_resolution,
      'externalChargeId', v_external_id,
      'resent', false,
      'externalEffects', false
    ))
  );
  return jsonb_build_object('id', c.id, 'status', p_resolution, 'externalEffects', false);
end;
$$;
revoke all on function public.eva_gateway_charge_review_resolve(uuid, text, text, text)
  from public, anon;
grant execute on function public.eva_gateway_charge_review_resolve(uuid, text, text, text)
  to authenticated;

commit;
