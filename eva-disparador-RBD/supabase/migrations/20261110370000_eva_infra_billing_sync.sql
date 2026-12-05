-- Contas de infraestrutura (GitHub, Supabase, Contabo) entram sozinhas em contas a pagar. Follows 20261110300000.
--
-- Nenhum dos três fornecedores tem API de fatura. Um coletor diário (Edge Function
-- infra-billing-sync, chamada pelo agendador) lê o custo real que cada um expõe:
--   - GitHub: uso/custo do mês da organização (soma do netAmount, USD);
--   - Supabase: plano da organização + addons por projeto (USD);
--   - Contabo: instâncias e preço do produto (preço cadastrado pela Diretoria, moeda do contrato).
-- A função converte para BRL pelo PTAX do dia (BCB), guarda moeda, valor original e câmbio e chama
-- o tick abaixo, que grava uma leitura por fornecedor e mês e uma conta a pagar por mês de
-- competência (legacy_source infra_github | infra_supabase | infra_contabo, legacy_id AAAA-MM).
-- A conta do mês de competência M vence no dia configurado de M+1 (padrão dia 1; a Diretoria ajusta).
--
-- Regras:
--   - Flag eva.infra_billing_sync nasce DESLIGADA; sem ela o tick não grava nada.
--   - Só atualiza conta 'pending'. Aprovada, paga ou cancelada nunca é reescrita.
--   - Nenhum segredo no banco: tokens ficam nos secrets da Edge Function.
--
-- dono: Diretoria (Ederson) cria os secrets, liga o job no agendador e a flag eva.infra_billing_sync.
-- Migration aditiva: duas tabelas novas em private (RLS ligada, sem acesso do cliente), funções novas
-- e uma flag. Nada existente é alterado.
begin;

-- ── 1. Flag (desligada) ─────────────────────────────────────────────────────────────────────
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.infra_billing_sync',
  false,
  jsonb_build_object(
    'description', 'Leitura diária do custo de GitHub, Supabase e Contabo e lançamento em contas a pagar.',
    'release', 'eva_infra_billing_sync_20261110'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Configuração por empresa e fornecedor ────────────────────────────────────────────────
-- due_day: dia do vencimento no mês seguinte à competência (padrão 1).
-- extra: preços que a API não entrega. Chaves aceitas (validadas na RPC de ajuste):
--   contaboPrices   {"V45": {"amount": 12.5, "currency": "EUR"}}  (valor mensal por produto)
--   supabasePlanUsd número (mensalidade do plano da organização; padrão 25 = Pro)
-- last_*: estado da última leitura, só códigos fixos (nunca o corpo da resposta do fornecedor).
create table private.eva_infra_billing_config (
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  supplier_key text not null check (supplier_key in ('infra_github', 'infra_supabase', 'infra_contabo')),
  due_day smallint not null default 1 check (due_day between 1 and 28),
  extra jsonb not null default '{}'::jsonb check (jsonb_typeof(extra) = 'object'),
  last_attempt_at timestamptz,
  last_success_at timestamptz,
  last_error text check (last_error is null or char_length(last_error) <= 80),
  updated_at timestamptz not null default now(),
  primary key (empresa_id, supplier_key)
);
alter table private.eva_infra_billing_config enable row level security;
revoke all on table private.eva_infra_billing_config from public, anon, authenticated;

-- ── 3. Leituras (uma por fornecedor e mês de competência) ───────────────────────────────────
create table private.eva_infra_billing_readings (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  supplier_key text not null check (supplier_key in ('infra_github', 'infra_supabase', 'infra_contabo')),
  competence_month date not null check (competence_month = date_trunc('month', competence_month)::date),
  currency text not null check (currency in ('BRL', 'USD', 'EUR')),
  original_cents bigint not null check (original_cents >= 0),
  fx_rate numeric(14, 6) check (fx_rate is null or fx_rate > 0),
  amount_cents bigint not null check (amount_cents >= 0),
  detail jsonb not null default '{}'::jsonb check (jsonb_typeof(detail) = 'object'),
  read_at timestamptz not null default now(),
  unique (empresa_id, supplier_key, competence_month),
  check ((currency = 'BRL') = (fx_rate is null))
);
alter table private.eva_infra_billing_readings enable row level security;
revoke all on table private.eva_infra_billing_readings from public, anon, authenticated;

-- ── 4. Empresas com a flag ligada e a configuração de cada fornecedor ───────────────────────
-- SECURITY DEFINER (justificativa): lê tabelas privadas; só service_role executa (a Edge Function).
create function public.eva_infra_billing_enabled_empresas()
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'infra_billing_service_role_required' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'empresaId', e.id,
      'suppliers', (
        select jsonb_object_agg(s.k, jsonb_build_object(
          'dueDay', coalesce(c.due_day, 1), 'extra', coalesce(c.extra, '{}'::jsonb)))
        from unnest(array['infra_github', 'infra_supabase', 'infra_contabo']) as s(k)
        left join private.eva_infra_billing_config c on c.empresa_id = e.id and c.supplier_key = s.k)
    ))
    from public.crm_empresas e
    where private.eva_chips_flag(e.id, 'eva.infra_billing_sync')), '[]'::jsonb);
end; $$;
revoke all on function public.eva_infra_billing_enabled_empresas() from public, anon, authenticated;
grant execute on function public.eva_infra_billing_enabled_empresas() to service_role;

-- ── 5. Tick: grava leituras e contas a pagar ────────────────────────────────────────────────
-- p_readings: {"readings":[{supplier_key, competence_month 'AAAA-MM-01', currency, original_cents,
--   fx_rate (null em BRL), detail}], "errors":[{supplier_key, code}]}
-- SECURITY DEFINER (justificativa): contas a pagar não aceitam escrita do cliente (20260814051500);
-- só service_role executa. Com a flag desligada não grava nada. Só atualiza conta 'pending'.
create function public.eva_infra_billing_tick(p_empresa_id uuid, p_readings jsonb, p_on date default null)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_on date := coalesce(p_on, (pg_catalog.now() at time zone 'America/Sao_Paulo')::date);
  r record;
  v_due_day integer;
  v_key text;
  v_month date;
  v_currency text;
  v_original bigint;
  v_fx numeric;
  v_amount bigint;
  v_due date;
  v_written integer := 0;
  v_rows integer;
  v_read integer := 0;
  v_skipped integer := 0;
  v_names constant jsonb := jsonb_build_object(
    'infra_github', 'GitHub', 'infra_supabase', 'Supabase', 'infra_contabo', 'Contabo');
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'infra_billing_service_role_required' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_readings is null or jsonb_typeof(p_readings) <> 'object' then
    raise exception 'infra_billing_invalid_input' using errcode = '22023';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.infra_billing_sync') then
    return jsonb_build_object('written', 0, 'reason', 'infra_billing_flag_disabled');
  end if;

  for r in select e as item from jsonb_array_elements(coalesce(p_readings->'readings', '[]'::jsonb)) e loop
    v_key := r.item->>'supplier_key';
    begin
      v_month := (r.item->>'competence_month')::date;
      v_currency := r.item->>'currency';
      v_original := (r.item->>'original_cents')::bigint;
      v_fx := nullif(r.item->>'fx_rate', '')::numeric;
    exception when others then
      v_skipped := v_skipped + 1;
      continue;
    end;
    if v_key is null or not (v_names ? v_key) or v_month is null
       or v_month <> date_trunc('month', v_month)::date
       or v_currency not in ('BRL', 'USD', 'EUR') or v_original is null or v_original < 0
       or (v_currency = 'BRL') <> (v_fx is null) or (v_fx is not null and v_fx <= 0) then
      v_skipped := v_skipped + 1;
      continue;
    end if;
    v_amount := round(v_original * coalesce(v_fx, 1))::bigint;

    insert into private.eva_infra_billing_readings(
      empresa_id, supplier_key, competence_month, currency, original_cents, fx_rate, amount_cents, detail, read_at
    ) values (
      p_empresa_id, v_key, v_month, v_currency, v_original, v_fx, v_amount,
      case when jsonb_typeof(r.item->'detail') = 'object' then r.item->'detail' else '{}'::jsonb end, now()
    ) on conflict (empresa_id, supplier_key, competence_month) do update
      set currency = excluded.currency, original_cents = excluded.original_cents, fx_rate = excluded.fx_rate,
          amount_cents = excluded.amount_cents, detail = excluded.detail, read_at = excluded.read_at;
    v_read := v_read + 1;

    insert into private.eva_infra_billing_config(empresa_id, supplier_key)
    values (p_empresa_id, v_key) on conflict (empresa_id, supplier_key) do nothing;
    update private.eva_infra_billing_config
       set last_attempt_at = now(), last_success_at = now(), last_error = null
     where empresa_id = p_empresa_id and supplier_key = v_key;
    select c.due_day into v_due_day from private.eva_infra_billing_config c
     where c.empresa_id = p_empresa_id and c.supplier_key = v_key;

    continue when v_amount <= 0;
    v_due := (v_month + interval '1 month')::date + (v_due_day - 1);
    insert into public.eva_finance_payables(
      empresa_id, description, supplier_name, due_date, amount_cents, status, legacy_source, legacy_id,
      competence_date, account_code
    ) values (
      p_empresa_id, 'Fatura ' || (v_names->>v_key) || ' ' || to_char(v_month, 'MM/YYYY'), v_names->>v_key,
      v_due, v_amount, 'pending', v_key, to_char(v_month, 'YYYY-MM'), v_month, '4.04'
    ) on conflict (empresa_id, legacy_source, legacy_id) do update
      set amount_cents = excluded.amount_cents, due_date = excluded.due_date, updated_at = now()
      where public.eva_finance_payables.status = 'pending'
        and (public.eva_finance_payables.amount_cents, public.eva_finance_payables.due_date)
            is distinct from (excluded.amount_cents, excluded.due_date);
    get diagnostics v_rows = row_count;
    v_written := v_written + v_rows;
  end loop;

  -- Falhas: só código fixo, nunca o corpo da resposta do fornecedor.
  for r in select e as item from jsonb_array_elements(coalesce(p_readings->'errors', '[]'::jsonb)) e loop
    v_key := r.item->>'supplier_key';
    continue when v_key is null or not (v_names ? v_key);
    insert into private.eva_infra_billing_config(empresa_id, supplier_key)
    values (p_empresa_id, v_key) on conflict (empresa_id, supplier_key) do nothing;
    update private.eva_infra_billing_config
       set last_attempt_at = now(),
           last_error = left(regexp_replace(coalesce(r.item->>'code', 'unknown'), '[^a-z0-9_]', '', 'g'), 80)
     where empresa_id = p_empresa_id and supplier_key = v_key;
  end loop;

  return jsonb_build_object('written', v_written, 'read', v_read, 'skipped', v_skipped, 'on', v_on);
end; $$;
revoke all on function public.eva_infra_billing_tick(uuid, jsonb, date) from public, anon, authenticated;
grant execute on function public.eva_infra_billing_tick(uuid, jsonb, date) to service_role;

-- ── 6. Leitura para a Diretoria (painel em Integrações) ─────────────────────────────────────
-- SECURITY DEFINER (justificativa): tabelas privadas; só o dono (Diretoria) lê, conferido por
-- eva_revenda_assert_owner antes de qualquer leitura. search_path fixo; grant só a authenticated.
create function public.eva_infra_billing_status(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);
  return jsonb_build_object(
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.infra_billing_sync'),
    'suppliers', (
      select jsonb_agg(jsonb_build_object(
        'supplierKey', s.k,
        'dueDay', coalesce(c.due_day, 1),
        'lastAttemptAt', c.last_attempt_at,
        'lastSuccessAt', c.last_success_at,
        'lastError', c.last_error,
        'latest', (
          select jsonb_build_object(
            'competenceMonth', rd.competence_month,
            'currency', rd.currency,
            'originalCents', rd.original_cents,
            'fxRate', rd.fx_rate,
            'amountCents', rd.amount_cents,
            'readAt', rd.read_at,
            'dueDate', (rd.competence_month + interval '1 month')::date + (coalesce(c.due_day, 1) - 1),
            'payableStatus', (select p.status from public.eva_finance_payables p
                               where p.empresa_id = p_empresa_id and p.legacy_source = s.k
                                 and p.legacy_id = to_char(rd.competence_month, 'YYYY-MM')))
          from private.eva_infra_billing_readings rd
          where rd.empresa_id = p_empresa_id and rd.supplier_key = s.k
          order by rd.competence_month desc limit 1)
      ) order by s.k)
      from unnest(array['infra_contabo', 'infra_github', 'infra_supabase']) as s(k)
      left join private.eva_infra_billing_config c on c.empresa_id = p_empresa_id and c.supplier_key = s.k));
end; $$;
revoke all on function public.eva_infra_billing_status(uuid) from public, anon;
grant execute on function public.eva_infra_billing_status(uuid) to authenticated;

-- ── 7. Ajuste pela Diretoria: dia do vencimento e preços ────────────────────────────────────
-- SECURITY DEFINER (justificativa): tabela privada; só o dono (Diretoria) ajusta. p_extra só aceita
-- as chaves contaboPrices (objeto) e supabasePlanUsd (número positivo); o resto é recusado.
create function public.eva_infra_billing_config_set(
  p_empresa_id uuid, p_supplier_key text, p_due_day integer, p_extra jsonb default null
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_extra jsonb := coalesce(p_extra, '{}'::jsonb);
  k text;
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);
  if p_supplier_key is null or p_supplier_key not in ('infra_github', 'infra_supabase', 'infra_contabo')
     or p_due_day is null or p_due_day not between 1 and 28 or jsonb_typeof(v_extra) <> 'object' then
    raise exception 'infra_billing_invalid_input' using errcode = '22023';
  end if;
  for k in select jsonb_object_keys(v_extra) loop
    if k = 'contaboPrices' and jsonb_typeof(v_extra->k) = 'object' then continue; end if;
    if k = 'supabasePlanUsd' and jsonb_typeof(v_extra->k) = 'number' and (v_extra->>k)::numeric > 0 then continue; end if;
    raise exception 'infra_billing_invalid_extra' using errcode = '22023';
  end loop;
  insert into private.eva_infra_billing_config(empresa_id, supplier_key, due_day, extra, updated_at)
  values (p_empresa_id, p_supplier_key, p_due_day, case when p_extra is null then '{}'::jsonb else v_extra end, now())
  on conflict (empresa_id, supplier_key) do update
    set due_day = excluded.due_day,
        extra = case when p_extra is null then private.eva_infra_billing_config.extra else excluded.extra end,
        updated_at = now();
  return jsonb_build_object('supplierKey', p_supplier_key, 'dueDay', p_due_day);
end; $$;
revoke all on function public.eva_infra_billing_config_set(uuid, text, integer, jsonb) from public, anon;
grant execute on function public.eva_infra_billing_config_set(uuid, text, integer, jsonb) to authenticated;

notify pgrst, 'reload schema';
commit;
