-- Financeiro: custo mínimo da LSX no custo estimado e no DRE, e taxa do Asaas no razão
-- (trem "vender", frente financeiro, 2026-11-09). Follows 20261107110000.
--
-- 1. Mínimo mensal da LSX (achado 3.3-A). O contrato com a LSX cobra um piso por mês, mesmo com
--    poucas vidas. O valor NÃO está em código: vive em private.eva_lsx_contract_terms, uma linha
--    por versão, com início de vigência, quem aprovou e o motivo. A tabela também guarda como a
--    tabela de faixas da LSX é lida (basis):
--      all_lives   = todas as vidas pagam o valor por vida da faixa em que o total cai;
--      progressive = cada faixa cobra só as vidas que cabem nela.
--    A tabela da LSX ainda não define qual das duas vale; o dono escolhe ao cadastrar.
--    Custo do mês = greatest(mínimo, custo variável das vidas). Sem termos cadastrados, nada muda.
--    - eva_lsx_supplier_status ganha, com a flag ligada, os campos minimumMonthlyCents,
--      estimatedMonthlyWithMinimumCents e minimumApplied (os campos antigos ficam como estão).
--    - eva_finance_lsx_monthly_cost_post lança o custo do mês no razão (conta 3.01), uma vez por
--      mês (idempotente), só para a Diretoria e só com a flag ligada. Nada chama isso sozinho e
--      nenhum mês antigo é lançado por esta migration: é só o caminho.
--
-- 2. Taxa do Asaas (achado 5.3-A). A conferência mostrou que eva_finance_post_provider_fee
--    (20260906161626) já lança a taxa na conta 5.03 a cada recebível disponível, uma vez
--    (receivable:<id>/provider_fee), e o DRE a soma em financialResultCents/managementResultCents.
--    Esta migration NÃO lança nada em dobro. Ela só:
--    - dá à linha da taxa a data de competência de São Paulo (available_at::date usava UTC e
--      jogava um recebimento das 22h do último dia para o mês seguinte);
--    - cria o caminho do estorno compensatório da taxa (eva_finance_reverse_provider_fee), sob
--      flag, que repete a mesma conta com crédito. O estorno do pagamento continua NÃO devolvendo
--      a taxa sozinho (decisão de 20260906161626): só quando a Diretoria confirmar que o Asaas
--      devolveu a taxa.
--
-- Migration aditiva: tabela e funções novas; as flags nascem desligadas; recebíveis, pagamentos,
-- comissão, repasse de franquia e o provedor não são tocados.
begin;

-- dono: a Diretoria liga eva.finance_lsx_minimum e eva.finance_provider_fee_reversal por empresa.
insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.finance_lsx_minimum', false, '{}'::jsonb),
  ('eva.finance_provider_fee_reversal', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- Conta 3.01 (custo direto do serviço) já existe nas empresas ativas; garante para as demais.
insert into private.eva_finance_chart_accounts(empresa_id, code, name, account_group, dre_section, version)
select e.id, '3.01', 'Custo direto do serviço', 'direct_cost', 'direct_costs', 1
  from public.crm_empresas e
 where e.active
on conflict (empresa_id, code, version) do nothing;

-- ── 1. Termos do contrato com a LSX ─────────────────────────────────────────────────────────
create table private.eva_lsx_contract_terms (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  version text not null check (char_length(btrim(version)) between 3 and 80),
  monthly_minimum_cents bigint not null check (monthly_minimum_cents >= 0),
  tier_basis text not null check (tier_basis in ('all_lives', 'progressive')),
  effective_from date not null,
  effective_until date check (effective_until is null or effective_until > effective_from),
  reason text not null check (char_length(btrim(reason)) between 5 and 500),
  approved_by uuid not null references auth.users(id),
  created_at timestamptz not null default now(),
  unique (empresa_id, version)
);
alter table private.eva_lsx_contract_terms enable row level security;
revoke all on table private.eva_lsx_contract_terms from public, anon, authenticated;

-- Termos são evidência: nunca editados nem apagados, só substituídos por uma versão nova.
create function private.eva_lsx_contract_terms_immutable() returns trigger
language plpgsql set search_path = pg_catalog as $$
begin
  raise exception 'lsx_contract_terms_immutable' using errcode = '42501';
end; $$;
create trigger trg_eva_lsx_contract_terms_immutable
  before update or delete on private.eva_lsx_contract_terms
  for each row execute function private.eva_lsx_contract_terms_immutable();
revoke all on function private.eva_lsx_contract_terms_immutable() from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): a tabela é privada; só o dono (Diretoria) cadastra, e a função
-- confere isso com eva_revenda_assert_owner antes de gravar. search_path vazio; grant só a authenticated.
create function public.eva_lsx_contract_terms_register(
  p_empresa_id uuid, p_version text, p_monthly_minimum_cents bigint, p_tier_basis text,
  p_effective_from date, p_effective_until date, p_reason text
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_existing private.eva_lsx_contract_terms;
  v_id uuid;
begin
  if char_length(btrim(coalesce(p_version, ''))) not between 3 and 80
    or p_monthly_minimum_cents is null or p_monthly_minimum_cents < 0
    or p_tier_basis is null or p_tier_basis not in ('all_lives', 'progressive')
    or p_effective_from is null
    or (p_effective_until is not null and p_effective_until <= p_effective_from)
    or char_length(btrim(coalesce(p_reason, ''))) not between 5 and 500 then
    raise exception 'lsx_contract_terms_invalid_input' using errcode = '22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('lsx-terms:' || p_empresa_id::text, 0));
  select * into v_existing from private.eva_lsx_contract_terms t
   where t.empresa_id = p_empresa_id and t.version = btrim(p_version);
  if found then
    if v_existing.monthly_minimum_cents is distinct from p_monthly_minimum_cents
      or v_existing.tier_basis is distinct from p_tier_basis
      or v_existing.effective_from is distinct from p_effective_from
      or v_existing.effective_until is distinct from p_effective_until then
      raise exception 'lsx_contract_terms_version_conflict' using errcode = '22023';
    end if;
    return jsonb_build_object('id', v_existing.id, 'version', v_existing.version, 'replayed', true);
  end if;
  insert into private.eva_lsx_contract_terms(
    empresa_id, version, monthly_minimum_cents, tier_basis, effective_from, effective_until, reason, approved_by
  ) values (
    p_empresa_id, btrim(p_version), p_monthly_minimum_cents, p_tier_basis, p_effective_from,
    p_effective_until, btrim(p_reason), v_actor
  ) returning id into v_id;
  return jsonb_build_object('id', v_id, 'version', btrim(p_version), 'replayed', false);
end; $$;
revoke all on function public.eva_lsx_contract_terms_register(uuid, text, bigint, text, date, date, text)
  from public, anon;
grant execute on function public.eva_lsx_contract_terms_register(uuid, text, bigint, text, date, date, text)
  to authenticated;

-- ── 2. Custo mensal = greatest(mínimo, vidas x referência) ─────────────────────────────────
-- Pura (não lê flag): quem chama decide se usa. Faixas e valor por vida vêm das referências já
-- aprovadas (eva_franchise_lsx_cost_references); o mínimo e a leitura da faixa vêm dos termos.
create function private.eva_lsx_monthly_cost(p_empresa_id uuid, p_on date, p_lives integer)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_terms private.eva_lsx_contract_terms;
  v_ref private.eva_franchise_lsx_cost_references;
  v_ref_version text;
  v_variable bigint;
  v_min bigint;
  v_lives integer := greatest(coalesce(p_lives, 0), 0);
begin
  select * into v_terms from private.eva_lsx_contract_terms t
   where t.empresa_id = p_empresa_id and t.effective_from <= p_on
     and (t.effective_until is null or t.effective_until > p_on)
   order by t.effective_from desc, t.created_at desc limit 1;

  -- Referência em vigor: a versão da linha mais recente que cobre a data.
  select r.version into v_ref_version from private.eva_franchise_lsx_cost_references r
   where r.empresa_id = p_empresa_id and r.effective_from <= p_on
     and (r.effective_until is null or r.effective_until > p_on)
   order by r.effective_from desc, r.created_at desc limit 1;

  if v_ref_version is not null then
    if coalesce(v_terms.tier_basis, 'all_lives') = 'progressive' then
      -- Cada faixa cobra só as vidas que cabem nela (vidas contam a partir de 1).
      select coalesce(sum(
               greatest(least(v_lives, coalesce(r.max_lives, v_lives)) - greatest(r.min_lives, 1) + 1, 0)::bigint
               * r.cost_per_life_cents), 0)
        into v_variable
        from private.eva_franchise_lsx_cost_references r
       where r.empresa_id = p_empresa_id and r.version = v_ref_version
         and r.effective_from <= p_on and (r.effective_until is null or r.effective_until > p_on);
    else
      -- Todas as vidas pagam o valor da faixa em que o total cai (a regra da estimativa antiga).
      select * into v_ref from private.eva_franchise_lsx_cost_references r
       where r.empresa_id = p_empresa_id and r.version = v_ref_version
         and r.effective_from <= p_on and (r.effective_until is null or r.effective_until > p_on)
         and r.min_lives <= v_lives and (r.max_lives is null or v_lives <= r.max_lives)
       order by r.effective_from desc, r.created_at desc limit 1;
      v_variable := case when v_ref.id is null then null else v_lives::bigint * v_ref.cost_per_life_cents end;
    end if;
  end if;

  v_min := v_terms.monthly_minimum_cents;
  return jsonb_build_object(
    'lives', v_lives,
    'basis', coalesce(v_terms.tier_basis, 'all_lives'),
    'termsVersion', v_terms.version,
    'referenceVersion', v_ref_version,
    'variableCents', v_variable,
    'minimumCents', v_min,
    -- Sem termos e sem referência não há custo para afirmar (falha fechada); com termos, o piso vale.
    'costCents', case
      when v_min is null and v_variable is null then null
      else greatest(coalesce(v_min, 0), coalesce(v_variable, 0)) end,
    'minimumApplied', v_min is not null and v_min > coalesce(v_variable, 0),
    'referenceMissing', v_variable is null);
end; $$;
revoke all on function private.eva_lsx_monthly_cost(uuid, date, integer)
  from public, anon, authenticated, service_role;

-- Campos extras da tela do fornecedor LSX. Com a flag desligada devolve {} e a tela fica igual.
create function private.eva_lsx_cost_status_extra(p_empresa_id uuid, p_lives integer, p_on date)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare v_cost jsonb;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.finance_lsx_minimum') then return '{}'::jsonb; end if;
  v_cost := private.eva_lsx_monthly_cost(p_empresa_id, p_on, p_lives);
  return jsonb_build_object(
    'minimumMonthlyCents', v_cost->'minimumCents',
    'estimatedMonthlyWithMinimumCents', v_cost->'costCents',
    'minimumApplied', v_cost->'minimumApplied',
    'tierBasis', v_cost->'basis');
end; $$;
revoke all on function private.eva_lsx_cost_status_extra(uuid, integer, date)
  from public, anon, authenticated, service_role;

-- Aplica o complemento à tela existente por troca de texto, conferindo que a definição não mudou.
create function private.eva_finance_lsx_minimo_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $$
declare v_def text := pg_catalog.pg_get_functiondef(p_target); v_acl aclitem[]; v_owner oid;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = p_target;
  if strpos(v_def, p_old) = 0 or strpos(substr(v_def, strpos(v_def, p_old) + length(p_old)), p_old) > 0 then
    raise exception 'finance_lsx_minimo_patch_mismatch: %', p_target;
  end if;
  execute replace(v_def, p_old, p_new);
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = p_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'finance_lsx_minimo_patch_identity_changed: %', p_target;
  end if;
end; $$;

select private.eva_finance_lsx_minimo_patch('public.eva_lsx_supplier_status(uuid)'::regprocedure,
  $old$else v_covered::bigint * v_ref.cost_per_life_cents end);$old$,
  $new$else v_covered::bigint * v_ref.cost_per_life_cents end)
    || private.eva_lsx_cost_status_extra(p_empresa_id, v_covered, v_today);$new$);

drop function private.eva_finance_lsx_minimo_patch(regprocedure, text, text);

-- Lança o custo da LSX do mês no razão (conta 3.01). Uma vez por mês: o primeiro cálculo vale.
-- Não há nenhum chamador automático e nada é lançado por esta migration.
create function private.eva_finance_post_lsx_monthly_cost(p_empresa_id uuid, p_month date)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_month date := date_trunc('month', p_month)::date;
  v_lives integer;
  v_cost jsonb;
  v_terms_id uuid;
  v_date date;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.finance_lsx_minimum') then
    return jsonb_build_object('posted', 0, 'reason', 'lsx_minimum_flag_disabled');
  end if;
  if v_month > date_trunc('month', v_today)::date then
    return jsonb_build_object('posted', 0, 'reason', 'month_in_future');
  end if;
  if not private.eva_finance_period_is_open(p_empresa_id, v_month) then
    return jsonb_build_object('posted', 0, 'reason', 'period_closed');
  end if;
  v_date := least(v_today, ((v_month + interval '1 month')::date - 1));
  v_lives := private.eva_franchise_company_covered_lives(p_empresa_id);
  v_cost := private.eva_lsx_monthly_cost(p_empresa_id, v_date, v_lives);
  if v_cost->'costCents' is null or v_cost->>'costCents' is null or (v_cost->>'costCents')::bigint <= 0 then
    return jsonb_build_object('posted', 0, 'reason', 'no_cost_basis');
  end if;
  select t.id into v_terms_id from private.eva_lsx_contract_terms t
   where t.empresa_id = p_empresa_id and t.version = v_cost->>'termsVersion';
  insert into private.eva_finance_management_entries(
    empresa_id, event_key, line_key, entry_date, competence_month, account_code, direction, amount_cents,
    ledger_scope, source_entity_type, source_entity_id, trust_level, metadata
  ) values (
    p_empresa_id, 'lsx_monthly_cost:' || to_char(v_month, 'YYYY-MM'), 'lsx_cost', v_date, v_month,
    '3.01', 'debit', (v_cost->>'costCents')::bigint, 'corporate', 'eva_lsx_contract_terms', v_terms_id,
    'verified_by_eva', v_cost
  ) on conflict (empresa_id, event_key, line_key) do nothing;
  return jsonb_build_object('posted', 1, 'month', v_month, 'costCents', (v_cost->>'costCents')::bigint,
    'minimumApplied', (v_cost->>'minimumApplied')::boolean);
end; $$;
revoke all on function private.eva_finance_post_lsx_monthly_cost(uuid, date)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): o razão é privado; só o dono (Diretoria) lança, conferido por
-- eva_revenda_assert_owner. search_path fixo; grant só a authenticated.
create function public.eva_finance_lsx_monthly_cost_post(p_empresa_id uuid, p_month date)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);
  if p_month is null then raise exception 'lsx_monthly_cost_month_required' using errcode = '22023'; end if;
  return private.eva_finance_post_lsx_monthly_cost(p_empresa_id, p_month);
end; $$;
revoke all on function public.eva_finance_lsx_monthly_cost_post(uuid, date) from public, anon;
grant execute on function public.eva_finance_lsx_monthly_cost_post(uuid, date) to authenticated;

-- ── 3. Taxa do Asaas no razão: data de São Paulo e estorno compensatório ────────────────────
-- Mesma função de 20260906161626 (mesma chave receivable:<id>/provider_fee, mesma conta 5.03,
-- mesmo gate finance_posting); só a data de competência passa a ser a de São Paulo.
create or replace function private.eva_finance_post_provider_fee(p_payment_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private
as $$
declare v_r public.eva_finance_receivables; v_c public.eva_finance_contracts; v_unit uuid; v_date date;
begin
  select * into v_r from public.eva_finance_receivables where payment_id = p_payment_id;
  if not found or v_r.status <> 'available' or v_r.reversed_at is not null or v_r.provider_fee_amount_cents <= 0 then
    return jsonb_build_object('posted', 0, 'reason', 'no_available_provider_fee');
  end if;
  if not private.eva_v11_runtime_gate_enabled(v_r.empresa_id, 'finance_posting') then
    return jsonb_build_object('posted', 0, 'reason', 'finance_posting_gate_disabled');
  end if;
  select * into v_c from public.eva_finance_contracts where id = v_r.source_contract_id;
  v_unit := private.eva_management_business_unit_for_contract(v_r.source_contract_id);
  v_date := coalesce((v_r.available_at at time zone 'America/Sao_Paulo')::date,
    (v_r.created_at at time zone 'America/Sao_Paulo')::date,
    (pg_catalog.now() at time zone 'America/Sao_Paulo')::date);
  insert into private.eva_finance_management_entries(
    empresa_id, event_key, line_key, entry_date, competence_month, account_code, direction, amount_cents,
    ledger_scope, business_unit_id, customer_id, contract_id, seller_user_id, source_entity_type,
    source_entity_id, trust_level, metadata
  ) values (
    v_r.empresa_id, 'receivable:' || v_r.id::text, 'provider_fee', v_date, date_trunc('month', v_date)::date,
    '5.03', 'debit', v_r.provider_fee_amount_cents, 'corporate', v_unit, v_c.customer_id, v_c.id,
    v_c.seller_user_id, 'eva_finance_receivable', v_r.id, 'verified_by_eva',
    jsonb_build_object('providerFeeReversal', 'requires_PAYMENT_FEE_REVERSAL')
  ) on conflict (empresa_id, event_key, line_key) do nothing;
  return jsonb_build_object('posted', 1, 'receivableId', v_r.id, 'providerFeeCents', v_r.provider_fee_amount_cents);
end $$;
revoke all on function private.eva_finance_post_provider_fee(uuid) from public, anon, authenticated, service_role;

-- Estorno compensatório da taxa: devolve em crédito o que a linha provider_fee lançou. Só roda com
-- a flag ligada, uma vez por recebível (idempotente) e sem contar em dobro: não faz nada se a taxa
-- nunca foi lançada. Não é chamado pelo estorno do pagamento; quem chama é a confirmação da
-- Diretoria de que o Asaas devolveu a taxa (PAYMENT_FEE_REVERSAL).
create function private.eva_finance_reverse_provider_fee(p_payment_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_r public.eva_finance_receivables;
  v_fee private.eva_finance_management_entries;
  v_date date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
begin
  select * into v_r from public.eva_finance_receivables where payment_id = p_payment_id;
  if not found then return jsonb_build_object('posted', 0, 'reason', 'receivable_not_found'); end if;
  if not private.eva_chips_flag(v_r.empresa_id, 'eva.finance_provider_fee_reversal') then
    return jsonb_build_object('posted', 0, 'reason', 'provider_fee_reversal_flag_disabled');
  end if;
  if char_length(btrim(coalesce(p_reason, ''))) < 5 then
    raise exception 'provider_fee_reversal_reason_required' using errcode = '22023';
  end if;
  select * into v_fee from private.eva_finance_management_entries e
   where e.empresa_id = v_r.empresa_id and e.event_key = 'receivable:' || v_r.id::text
     and e.line_key = 'provider_fee';
  if not found then return jsonb_build_object('posted', 0, 'reason', 'provider_fee_not_posted'); end if;
  insert into private.eva_finance_management_entries(
    empresa_id, event_key, line_key, entry_date, competence_month, account_code, direction, amount_cents,
    ledger_scope, business_unit_id, customer_id, contract_id, seller_user_id, source_entity_type,
    source_entity_id, trust_level, metadata
  ) values (
    v_fee.empresa_id, 'provider_fee_reversal:' || v_r.id::text, 'provider_fee', v_date,
    date_trunc('month', v_date)::date, v_fee.account_code, 'credit', v_fee.amount_cents, v_fee.ledger_scope,
    v_fee.business_unit_id, v_fee.customer_id, v_fee.contract_id, v_fee.seller_user_id,
    'eva_finance_receivable', v_r.id, 'verified_by_eva', jsonb_build_object('reason', btrim(p_reason))
  ) on conflict (empresa_id, event_key, line_key) do nothing;
  return jsonb_build_object('posted', 1, 'receivableId', v_r.id, 'providerFeeCents', v_fee.amount_cents);
end; $$;
revoke all on function private.eva_finance_reverse_provider_fee(uuid, text)
  from public, anon, authenticated, service_role;

commit;
