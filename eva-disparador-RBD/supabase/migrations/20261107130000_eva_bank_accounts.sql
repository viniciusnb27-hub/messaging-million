-- Conta bancária da EVA por empresa e por pessoa, para pagar comissão (decisões do dono, 05/11/2026).
--
-- O que entra (só aditivo):
-- * flag eva.bank_payouts, desligada, por empresa. Sem ela nada grava, e as leituras respondem vazio.
-- * public.eva_bank_accounts: uma tabela para os dois donos (empresa e pessoa) com provedor,
--   wallet_id e status. A chave Pix fica no Vault: aqui ficam só o tipo, a máscara e o NOME do
--   segredo. Trocar a chave cria uma linha nova e marca a anterior como 'replaced', para o pagamento
--   já aprovado continuar apontando para a chave que a Diretoria aprovou. A linha nova herda carteira,
--   provedor e ambiente, e conta ativa continua ativa: o pagamento é entre carteiras, e a chave Pix não
--   decide para onde ele vai.
-- * Carteira sempre com provedor e ambiente, e conta 'active' sempre com carteira: conta ativa que o
--   executor não enxerga não existe. A conta de pessoa precisa do ambiente para o dinheiro de teste
--   nunca quitar ordem real.
-- * private.eva_bank_account_events: trilha sem o valor da chave.
-- * public.eva_bank_my_account e public.eva_bank_my_pix_key_set.
--
-- A conta do vendedor é obrigatória (decisão 4): a aprovação do pagamento recusa quem não tem conta
-- (gatilho de 20261107130010). A conta da empresa só é gravada por service_role nesta versão.
-- Provedor não é chave estrangeira de eva_billing_providers: aquele cadastro é de cobrança, e os
-- bancos do contrato (banking-provider.ts) não estão lá.
--
-- Nenhum provedor chamado, nenhum dado existente alterado.
-- dono: Diretoria (Ederson) liga eva.bank_payouts por empresa depois da frente de execução.
-- SECURITY DEFINER (justificativa): eva_bank_my_account lê só a conta de auth.uid() e precisa de private,
-- onde authenticated não tem USAGE. eva_bank_my_pix_key_set grava no Vault, que o usuário não alcança, e
-- em tabela sem escrita para authenticated; ela só age sobre auth.uid(). Os testes de flag leem as
-- tabelas privadas de flag para as RPCs INVOKER e devolvem só um booleano. search_path vazio.
-- Rollback: forward-fix (desligar a flag; contas e segredos ficam guardados).
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled) values
  ('eva.bank_payouts', false) -- dono: conta bancária, saldo a pagar e razão da franquia
on conflict (flag_key) do nothing;

create function private.eva_bank_payouts_enabled(p_empresa_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(private.eva_patient_plan_flag(p_empresa_id, 'eva.bank_payouts'), false);
$$;
revoke all on function private.eva_bank_payouts_enabled(uuid) from public, anon, authenticated, service_role;
grant execute on function private.eva_bank_payouts_enabled(uuid) to authenticated, service_role;

-- A conta da pessoa não tem empresa: vale se a flag está ligada em alguma empresa dela.
create function private.eva_bank_payouts_enabled_for_me()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
      from public.crm_empresa_members m
     where m.user_id = (select auth.uid())
       and m.active
       and private.eva_bank_payouts_enabled(m.empresa_id)
  );
$$;
revoke all on function private.eva_bank_payouts_enabled_for_me() from public, anon, authenticated, service_role;
grant execute on function private.eva_bank_payouts_enabled_for_me() to authenticated;

create table public.eva_bank_accounts (
  id uuid primary key default gen_random_uuid(),
  owner_kind text not null check (owner_kind in ('empresa', 'person')),
  empresa_id uuid references public.crm_empresas(id) on delete restrict,
  user_id uuid references public.profiles(id) on delete restrict,
  provider text check (provider ~ '^[a-z][a-z0-9_]{1,30}$'),
  environment text check (environment in ('sandbox', 'production')),
  wallet_id text check (wallet_id ~ '^[^[:space:][:cntrl:]]{1,255}$'),
  status text not null default 'pending_validation'
    check (status in ('pending_validation', 'active', 'blocked', 'replaced', 'closed')),
  pix_key_type text check (pix_key_type in ('CPF', 'CNPJ', 'EMAIL', 'PHONE', 'EVP')),
  pix_key_masked text check (char_length(pix_key_masked) between 4 and 90),
  -- Só NOMES de segredo no Vault, nunca o valor.
  pix_key_vault_name text unique check (pix_key_vault_name ~ '^eva_bank/pix/[0-9a-f-]{36}$'),
  credential_vault_name text unique check (credential_vault_name ~ '^eva_bank/credential/[a-z0-9_./-]{3,100}$'),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint eva_bank_accounts_owner_shape check (
    (owner_kind = 'empresa' and empresa_id is not null and user_id is null
      and provider is not null and environment is not null)
    or (owner_kind = 'person' and user_id is not null and empresa_id is null)
  ),
  constraint eva_bank_accounts_pix_shape check (
    (pix_key_type is null) = (pix_key_masked is null)
    and (pix_key_type is null) = (pix_key_vault_name is null)
  ),
  constraint eva_bank_accounts_wallet_shape check (
    wallet_id is null or (provider is not null and environment is not null)
  ),
  constraint eva_bank_accounts_active_shape check (status <> 'active' or wallet_id is not null)
);

-- 'blocked' entra nos índices de propósito: trocar a chave não pode furar um bloqueio.
create unique index eva_bank_accounts_person_current_uidx
  on public.eva_bank_accounts(user_id)
  where owner_kind = 'person' and status in ('pending_validation', 'active', 'blocked');
create unique index eva_bank_accounts_empresa_current_uidx
  on public.eva_bank_accounts(empresa_id, provider, environment)
  where owner_kind = 'empresa' and status in ('pending_validation', 'active', 'blocked');
create unique index eva_bank_accounts_wallet_uidx
  on public.eva_bank_accounts(provider, environment, wallet_id)
  where wallet_id is not null and status in ('pending_validation', 'active', 'blocked');

alter table public.eva_bank_accounts enable row level security;
create policy eva_patient_auth_lock on public.eva_bank_accounts
  as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));
create policy eva_bank_accounts_own_read on public.eva_bank_accounts
  for select to authenticated
  using (owner_kind = 'person' and user_id = (select auth.uid()));
create policy eva_bank_accounts_empresa_c_level_read on public.eva_bank_accounts
  for select to authenticated
  using (owner_kind = 'empresa' and private.eva_finance_is_c_level(empresa_id));

-- O cliente não lê nome de segredo nem escreve: só estas colunas, e só o que a RLS deixar.
revoke all on table public.eva_bank_accounts from public, anon, authenticated;
grant select (
  id, owner_kind, empresa_id, user_id, provider, environment, wallet_id, status,
  pix_key_type, pix_key_masked, created_at, updated_at
) on public.eva_bank_accounts to authenticated;
grant select, insert, update on public.eva_bank_accounts to service_role;

create table private.eva_bank_account_events (
  id uuid primary key default gen_random_uuid(),
  bank_account_id uuid not null references public.eva_bank_accounts(id) on delete restrict,
  event_type text not null check (event_type ~ '^[a-z][a-z0-9_.]{2,80}$'),
  metadata jsonb not null default '{}'::jsonb,
  actor_user_id uuid references auth.users(id) on delete set null,
  occurred_at timestamptz not null default clock_timestamp()
);
create index eva_bank_account_events_account_idx
  on private.eva_bank_account_events(bank_account_id, occurred_at desc);
alter table private.eva_bank_account_events enable row level security;
create policy eva_bank_account_events_deny on private.eva_bank_account_events
  for all to authenticated using (false) with check (false);
revoke all on table private.eva_bank_account_events from public, anon, authenticated, service_role;

create function private.eva_bank_account_events_append_only()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception 'eva_bank_account_events_append_only' using errcode = '55000';
end;
$$;
revoke all on function private.eva_bank_account_events_append_only() from public, anon, authenticated, service_role;
create trigger eva_bank_account_events_append_only
  before update or delete on private.eva_bank_account_events
  for each row execute function private.eva_bank_account_events_append_only();

-- Devolve a chave no formato do DICT. O erro nunca leva o valor digitado.
create function private.eva_bank_pix_key_normalize(p_pix_key text, p_pix_key_type text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_key text := btrim(coalesce(p_pix_key, ''));
  v_valid boolean := false;
begin
  if p_pix_key_type = 'CPF' then
    v_key := regexp_replace(v_key, '[.[:space:]-]', '', 'g');
    v_valid := v_key ~ '^[0-9]{11}$';
  elsif p_pix_key_type = 'CNPJ' then
    -- O CNPJ alfanumérico vale desde julho de 2026.
    v_key := upper(regexp_replace(v_key, '[./[:space:]-]', '', 'g'));
    v_valid := v_key ~ '^[0-9A-Z]{12}[0-9]{2}$';
  elsif p_pix_key_type = 'PHONE' then
    v_key := regexp_replace(v_key, '[^0-9]', '', 'g');
    if char_length(v_key) in (10, 11) then
      v_key := '55' || v_key;
    end if;
    v_valid := v_key ~ '^55[1-9][0-9][0-9]{8,9}$';
    v_key := '+' || v_key;
  elsif p_pix_key_type = 'EMAIL' then
    v_key := lower(v_key);
    v_valid := char_length(v_key) <= 77
      and v_key ~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}$';
  elsif p_pix_key_type = 'EVP' then
    v_key := lower(v_key);
    v_valid := v_key ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  else
    raise exception 'bank_pix_key_type_invalid' using errcode = '22023';
  end if;
  if not v_valid then
    raise exception 'bank_pix_key_invalid' using errcode = '22023';
  end if;
  return v_key;
end;
$$;
revoke all on function private.eva_bank_pix_key_normalize(text, text) from public, anon, authenticated, service_role;

create function private.eva_bank_pix_key_mask(p_pix_key text, p_pix_key_type text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_pix_key_type
    when 'CPF' then '***.' || substr(p_pix_key, 4, 3) || '.' || substr(p_pix_key, 7, 3) || '-**'
    when 'CNPJ' then '**.' || substr(p_pix_key, 3, 3) || '.' || substr(p_pix_key, 6, 3) || '/****-**'
    when 'PHONE' then '+55 ** *****-' || right(p_pix_key, 4)
    when 'EMAIL' then left(p_pix_key, 1) || '***@' || split_part(p_pix_key, '@', 2)
    when 'EVP' then left(p_pix_key, 4) || '****' || right(p_pix_key, 4)
  end;
$$;
revoke all on function private.eva_bank_pix_key_mask(text, text) from public, anon, authenticated, service_role;

create function public.eva_bank_my_account()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_status text;
  v_masked text;
  v_provider text;
  v_debt bigint;
begin
  if v_user is null then
    raise exception 'bank_session_required' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled_for_me() then
    return jsonb_build_object(
      'status', 'disabled', 'pixKeyMasked', null, 'provider', null, 'debtCents', 0
    );
  end if;
  -- Saldo devedor de auth.uid(): comissão cancelada já paga (parte do vendedor) menos o que já foi
  -- baixado por abatimento. Tabelas criadas em 20261107130020/40; plpgsql resolve na execução.
  select coalesce(sum((c.allocation ->> 'sellerCents')::bigint), 0)
         - coalesce((
             select sum(o.amount_cents)
               from public.eva_bank_clawback_offsets o
              where o.seller_user_id = v_user and o.status = 'settled'
           ), 0)
    into v_debt
    from public.eva_bank_commission_clawbacks c
   where c.seller_user_id = v_user
     and c.status = 'allocated';
  select a.status, a.pix_key_masked, a.provider
    into v_status, v_masked, v_provider
    from public.eva_bank_accounts a
   where a.owner_kind = 'person'
     and a.user_id = v_user
     and a.status in ('pending_validation', 'active', 'blocked');
  return jsonb_build_object(
    'status', coalesce(v_status, 'missing'),
    'pixKeyMasked', v_masked,
    'provider', v_provider,
    'debtCents', greatest(coalesce(v_debt, 0), 0)
  );
end;
$$;
revoke all on function public.eva_bank_my_account() from public, anon;
grant execute on function public.eva_bank_my_account() to authenticated;

create function public.eva_bank_my_pix_key_set(p_pix_key text, p_pix_key_type text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_type text := upper(btrim(coalesce(p_pix_key_type, '')));
  v_key text;
  v_masked text;
  v_current public.eva_bank_accounts;
  v_id uuid := gen_random_uuid();
  v_vault_name text;
  v_status text;
begin
  if v_user is null then
    raise exception 'bank_session_required' using errcode = '42501';
  end if;
  if not private.eva_bank_payouts_enabled_for_me() then
    raise exception 'bank_payouts_disabled' using errcode = '55000';
  end if;
  v_key := private.eva_bank_pix_key_normalize(p_pix_key, v_type);
  v_masked := private.eva_bank_pix_key_mask(v_key, v_type);

  perform pg_advisory_xact_lock(hashtextextended('eva_bank_person:' || v_user::text, 0));
  select * into v_current
    from public.eva_bank_accounts a
   where a.owner_kind = 'person'
     and a.user_id = v_user
     and a.status in ('pending_validation', 'active', 'blocked')
   for update;
  if v_current.status = 'blocked' then
    raise exception 'bank_account_blocked' using errcode = '55000';
  end if;
  if v_current.id is not null then
    update public.eva_bank_accounts set status = 'replaced', updated_at = now() where id = v_current.id;
  end if;

  -- Só a chave mudou: a carteira segue valendo, e o que estava ativo continua ativo.
  v_status := case when v_current.status = 'active' then 'active' else 'pending_validation' end;
  v_vault_name := 'eva_bank/pix/' || v_id::text;
  perform vault.create_secret(v_key, v_vault_name, 'Eva: chave Pix de pessoa para pagamento de comissão');
  insert into public.eva_bank_accounts(
    id, owner_kind, user_id, provider, environment, wallet_id, status,
    pix_key_type, pix_key_masked, pix_key_vault_name, created_by
  ) values (
    v_id, 'person', v_user, v_current.provider, v_current.environment, v_current.wallet_id, v_status,
    v_type, v_masked, v_vault_name, v_user
  );
  insert into private.eva_bank_account_events(bank_account_id, event_type, metadata, actor_user_id)
  values (
    v_id, 'person.pix_key_set',
    jsonb_build_object('pixKeyType', v_type, 'pixKeyMasked', v_masked, 'replacedAccountId', v_current.id),
    v_user
  );
  return jsonb_build_object(
    'status', v_status,
    'pixKeyMasked', v_masked,
    'provider', v_current.provider
  );
end;
$$;
revoke all on function public.eva_bank_my_pix_key_set(text, text) from public, anon;
grant execute on function public.eva_bank_my_pix_key_set(text, text) to authenticated;

comment on table public.eva_bank_accounts is
  'Conta bancária por empresa ou pessoa. Guarda só nomes de segredo no Vault, nunca chave Pix ou credencial.';

commit;
