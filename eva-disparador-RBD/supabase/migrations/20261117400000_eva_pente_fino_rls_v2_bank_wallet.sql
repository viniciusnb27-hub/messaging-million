-- Pente fino 09/11 (lote RLS v2): troca de carteira de pessoa com ordem aberta em outra empresa.
--
-- A conta bancária de pessoa é global (owner_kind='person', sem empresa). Em 20261107130300,
-- eva_bank_person_wallet_set deixava a Diretoria de A trocar a carteira já gravada de quem também
-- recebe de B; os repasses ainda abertos de B passariam a cair na carteira nova. Agora, só nesse caso
-- (carteira já gravada, troca para outra, ordem aberta de outra empresa para essa pessoa), recusa com
-- bank_wallet_other_empresa_open_orders. Primeira gravação e troca sem ordem aberta em outra empresa
-- seguem como antes. Mesma assinatura e GRANTs, sem efeito externo.

begin;

-- SECURITY DEFINER (justificativa): grava em eva_bank_accounts e na trilha em private, sem escrita por
-- GRANT; só a Diretoria da empresa passa, para pessoa daquela empresa e nunca para si mesma; não troca
-- a carteira já gravada enquanto outra empresa tem ordem aberta para a pessoa.
create or replace function public.eva_bank_person_wallet_set(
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

  -- 20261117400000: a conta é uma só para todas as empresas. A Diretoria desta empresa não troca a
  -- carteira já gravada enquanto outra empresa tem ordem aberta para a pessoa: os repasses dela
  -- cairiam na carteira nova. Primeira gravação e troca sem ordem aberta lá seguem livres.
  if v_current.wallet_id is not null
     and (v_current.wallet_id, v_current.provider, v_current.environment)
         is distinct from (v_wallet, v_provider, p_environment)
     and exists (
       select 1
         from public.eva_finance_payouts p
        where p.beneficiary_user_id = p_user_id
          and p.empresa_id <> p_empresa_id
          and p.status in ('requested', 'approved', 'processing', 'uncertain')
     ) then
    raise exception 'bank_wallet_other_empresa_open_orders' using errcode = '42501';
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

notify pgrst, 'reload schema';
commit;
