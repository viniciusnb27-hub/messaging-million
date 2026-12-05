-- Fatura mínima da LSX com vencimento no dia 25. Follows 20261109120000.
--
-- Regra do dono (2026-11-07):
--   - A LSX cobra um mínimo por mês: 500 vidas x valor por vida do contrato (R$ 6,90) = R$ 3.450,00.
--     O valor NÃO fica no código: a Diretoria cadastra pela tela (termos do contrato, 20261109120000).
--   - Fatura do mês = greatest(mínimo, vidas x valor por vida). Abaixo do mínimo, paga o mínimo;
--     acima, paga o valor real.
--   - A fatura do mês de uso M vence no dia 25 do mês M+1 (uso de outubro vence em 25/11).
--
-- O que muda:
--   1. private.eva_lsx_contract_terms ganha due_day (dia do vencimento, padrão 25). Coluna nova com
--      padrão: as linhas existentes não são reescritas e o gatilho de imutabilidade continua valendo.
--   2. private.eva_lsx_cost_status_extra (tela do fornecedor) passa a devolver também a próxima
--      fatura: mês de uso, vencimento, valor, se o mínimo foi aplicado e se já está no razão.
--      Continua devolvendo {} com a flag eva.finance_lsx_minimum desligada.
--   3. As próximas 12 faturas viram contas a pagar (eva_finance_payables, fornecedor LSX, conta
--      3.01, vencimento dia 25), e entram na previsão de caixa. A Diretoria atualiza os valores
--      pelo botão da tela (eva_lsx_invoice_payables_refresh).
--   4. public.eva_lsx_minimum_invoice_setup: um passo só para a Diretoria cadastrar o mínimo, o dia
--      do vencimento e ligar a flag da empresa, com auditoria; já gera as contas a pagar. Nada é
--      lançado no razão aqui.
--
-- Migration aditiva: coluna com padrão, funções novas ou trocadas com a mesma assinatura;
-- recebíveis, pagamentos, comissão, repasse de franquia e a LSX não são tocados.
begin;

-- ── 1. Dia do vencimento nos termos ─────────────────────────────────────────────────────────
alter table private.eva_lsx_contract_terms
  add column due_day smallint not null default 25 check (due_day between 1 and 28);

-- ── 2. Próxima fatura na tela do fornecedor ─────────────────────────────────────────────────
-- Vencimento: dia due_day deste mês se ainda não passou; senão, do mês seguinte. A fatura que
-- vence nesse dia é a do mês de uso anterior ao do vencimento. O valor usa as vidas cobertas de
-- hoje (a EVA não guarda a foto das vidas por mês); se o mês já foi lançado no razão, vale o
-- lançamento.
create or replace function private.eva_lsx_cost_status_extra(p_empresa_id uuid, p_lives integer, p_on date)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public, private as $$
declare
  v_cost jsonb;
  v_terms private.eva_lsx_contract_terms;
  v_due_day integer;
  v_due date;
  v_competence date;
  v_invoice_cost jsonb;
  v_posted bigint;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.finance_lsx_minimum') then return '{}'::jsonb; end if;
  v_cost := private.eva_lsx_monthly_cost(p_empresa_id, p_on, p_lives);

  select * into v_terms from private.eva_lsx_contract_terms t
   where t.empresa_id = p_empresa_id and t.effective_from <= p_on
     and (t.effective_until is null or t.effective_until > p_on)
   order by t.effective_from desc, t.created_at desc limit 1;
  v_due_day := coalesce(v_terms.due_day, 25);
  v_due := date_trunc('month', p_on)::date + (v_due_day - 1);
  if p_on > v_due then
    v_due := (date_trunc('month', p_on) + interval '1 month')::date + (v_due_day - 1);
  end if;
  v_competence := (date_trunc('month', v_due) - interval '1 month')::date;

  -- Custo do mês de uso, pelos termos e faixas em vigor no último dia daquele mês.
  v_invoice_cost := private.eva_lsx_monthly_cost(
    p_empresa_id, ((v_competence + interval '1 month')::date - 1), p_lives);
  select e.amount_cents into v_posted from private.eva_finance_management_entries e
   where e.empresa_id = p_empresa_id and e.event_key = 'lsx_monthly_cost:' || to_char(v_competence, 'YYYY-MM')
     and e.line_key = 'lsx_cost';

  return jsonb_build_object(
    'minimumMonthlyCents', v_cost->'minimumCents',
    'estimatedMonthlyWithMinimumCents', v_cost->'costCents',
    'minimumApplied', v_cost->'minimumApplied',
    'tierBasis', v_cost->'basis',
    'invoice', jsonb_build_object(
      'competenceMonth', v_competence,
      'dueDate', v_due,
      'dueDay', v_due_day,
      'amountCents', coalesce(to_jsonb(v_posted), v_invoice_cost->'costCents'),
      'variableCents', v_invoice_cost->'variableCents',
      'minimumCents', v_invoice_cost->'minimumCents',
      'minimumApplied', case when v_posted is null then v_invoice_cost->'minimumApplied'
                             else to_jsonb(v_posted = coalesce((v_invoice_cost->>'minimumCents')::bigint, -1)) end,
      'posted', v_posted is not null,
      'payableStatus', (select p.status from public.eva_finance_payables p
                         where p.empresa_id = p_empresa_id and p.legacy_source = 'lsx_invoice'
                           and p.legacy_id = to_char(v_competence, 'YYYY-MM'))));
end; $$;
revoke all on function private.eva_lsx_cost_status_extra(uuid, integer, date)
  from public, anon, authenticated, service_role;

-- ── 3. Fatura da LSX em contas a pagar ──────────────────────────────────────────────────────
-- Uma conta a pagar por mês de uso (legacy_source 'lsx_invoice', legacy_id 'AAAA-MM'), vencendo
-- no dia due_day do mês seguinte, para as próximas 12 faturas: assim a previsão de caixa
-- (eva_cash_forecast) já enxerga a LSX. Valor = greatest(mínimo, vidas de hoje x valor por vida).
-- Só atualiza o que ainda está 'pending': conta aprovada, paga ou cancelada não é tocada.
-- Sem flag, sem termos ou sem custo para afirmar, não grava nada.
create function private.eva_lsx_invoice_payables_sync(p_empresa_id uuid, p_on date)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_terms private.eva_lsx_contract_terms;
  v_due_day integer;
  v_first_due date;
  v_due date;
  v_competence date;
  v_lives integer;
  v_cost jsonb;
  v_amount bigint;
  v_written integer := 0;
  v_rows integer;
  i integer;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.finance_lsx_minimum') then
    return jsonb_build_object('written', 0, 'reason', 'lsx_minimum_flag_disabled');
  end if;
  select * into v_terms from private.eva_lsx_contract_terms t
   where t.empresa_id = p_empresa_id and t.effective_from <= p_on
     and (t.effective_until is null or t.effective_until > p_on)
   order by t.effective_from desc, t.created_at desc limit 1;
  if v_terms.id is null then
    return jsonb_build_object('written', 0, 'reason', 'lsx_terms_missing');
  end if;
  v_due_day := v_terms.due_day;
  v_first_due := date_trunc('month', p_on)::date + (v_due_day - 1);
  if p_on > v_first_due then
    v_first_due := (date_trunc('month', p_on) + interval '1 month')::date + (v_due_day - 1);
  end if;
  v_lives := private.eva_franchise_company_covered_lives(p_empresa_id);

  for i in 0..11 loop
    v_due := (date_trunc('month', v_first_due) + make_interval(months => i))::date + (v_due_day - 1);
    v_competence := (date_trunc('month', v_due) - interval '1 month')::date;
    v_cost := private.eva_lsx_monthly_cost(p_empresa_id, ((v_competence + interval '1 month')::date - 1), v_lives);
    v_amount := (v_cost->>'costCents')::bigint;
    continue when v_amount is null or v_amount <= 0;
    insert into public.eva_finance_payables(
      empresa_id, description, supplier_name, due_date, amount_cents, status, legacy_source, legacy_id,
      competence_date, account_code
    ) values (
      p_empresa_id, 'Fatura LSX ' || to_char(v_competence, 'MM/YYYY'), 'LSX', v_due, v_amount, 'pending',
      'lsx_invoice', to_char(v_competence, 'YYYY-MM'), v_competence, '3.01'
    ) on conflict (empresa_id, legacy_source, legacy_id) do update
      set amount_cents = excluded.amount_cents, due_date = excluded.due_date, updated_at = now()
      where public.eva_finance_payables.status = 'pending'
        and (public.eva_finance_payables.amount_cents, public.eva_finance_payables.due_date)
            is distinct from (excluded.amount_cents, excluded.due_date);
    get diagnostics v_rows = row_count;
    v_written := v_written + v_rows;
  end loop;
  return jsonb_build_object('written', v_written, 'firstDueDate', v_first_due);
end; $$;
revoke all on function private.eva_lsx_invoice_payables_sync(uuid, date)
  from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): contas a pagar não aceitam escrita do cliente
-- (20260814051500); só o dono (Diretoria) atualiza, conferido por eva_revenda_assert_owner.
create function public.eva_lsx_invoice_payables_refresh(p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  perform private.eva_revenda_assert_owner(p_empresa_id);
  return private.eva_lsx_invoice_payables_sync(p_empresa_id,
    (pg_catalog.now() at time zone 'America/Sao_Paulo')::date);
end; $$;
revoke all on function public.eva_lsx_invoice_payables_refresh(uuid) from public, anon;
grant execute on function public.eva_lsx_invoice_payables_refresh(uuid) to authenticated;

-- ── 4. Cadastro do mínimo pela Diretoria ────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): termos, flags e auditoria ficam no schema private; só o dono
-- (Diretoria) usa, conferido por eva_revenda_assert_owner antes de gravar. search_path fixo;
-- grant só a authenticated. Reenviar o mesmo cadastro não grava de novo (replayed).
create function public.eva_lsx_minimum_invoice_setup(
  p_empresa_id uuid, p_monthly_minimum_cents bigint, p_effective_from date, p_due_day integer, p_reason text
) returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
declare
  v_actor uuid := private.eva_revenda_assert_owner(p_empresa_id);
  v_version text;
  v_existing private.eva_lsx_contract_terms;
  v_id uuid;
  v_replayed boolean := false;
  v_previous jsonb;
begin
  if p_monthly_minimum_cents is null or p_monthly_minimum_cents <= 0
    or p_effective_from is null or p_due_day is null or p_due_day not between 1 and 28
    or char_length(btrim(coalesce(p_reason, ''))) not between 5 and 500 then
    raise exception 'lsx_minimum_invoice_invalid_input' using errcode = '22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('lsx-terms:' || p_empresa_id::text, 0));
  v_version := 'minimo-' || to_char(p_effective_from, 'YYYY-MM-DD') || '-' || p_monthly_minimum_cents::text
    || '-d' || p_due_day::text;

  select * into v_existing from private.eva_lsx_contract_terms t
   where t.empresa_id = p_empresa_id and t.version = v_version;
  if found then
    v_id := v_existing.id;
    v_replayed := true;
  else
    -- Termos são imutáveis: o novo vale a partir da sua data porque a leitura pega o início mais
    -- recente. Um termo novo não pode começar antes ou no mesmo dia de um já cadastrado.
    if exists (select 1 from private.eva_lsx_contract_terms t
                where t.empresa_id = p_empresa_id and t.effective_from >= p_effective_from) then
      raise exception 'lsx_minimum_invoice_overlaps_newer_terms' using errcode = '22023';
    end if;
    insert into private.eva_lsx_contract_terms(
      empresa_id, version, monthly_minimum_cents, tier_basis, effective_from, reason, approved_by, due_day
    ) values (
      p_empresa_id, v_version, p_monthly_minimum_cents, 'all_lives', p_effective_from, btrim(p_reason),
      v_actor, p_due_day
    ) returning id into v_id;
  end if;

  select to_jsonb(o) into v_previous from private.eva_feature_flag_overrides o
   where o.empresa_id = p_empresa_id and o.flag_key = 'eva.finance_lsx_minimum';
  if coalesce((v_previous->>'enabled')::boolean, false) is not true then
    insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config, updated_by, updated_at)
    values (p_empresa_id, 'eva.finance_lsx_minimum', true, '{}'::jsonb, v_actor, now())
    on conflict (empresa_id, flag_key) do update
      set enabled = true, updated_by = excluded.updated_by, updated_at = now();
    insert into private.eva_feature_flag_audit(empresa_id, flag_key, previous_value, new_value,
                                               reason, actor_user_id, actor_role)
    values (p_empresa_id, 'eva.finance_lsx_minimum', v_previous,
            jsonb_build_object('enabled', true, 'config', '{}'::jsonb),
            btrim(p_reason), v_actor, coalesce(auth.role(), ''));
  end if;

  return jsonb_build_object('id', v_id, 'version', v_version, 'replayed', v_replayed,
    'monthlyMinimumCents', p_monthly_minimum_cents, 'dueDay', p_due_day,
    'payables', private.eva_lsx_invoice_payables_sync(p_empresa_id,
      (pg_catalog.now() at time zone 'America/Sao_Paulo')::date));
end; $$;
revoke all on function public.eva_lsx_minimum_invoice_setup(uuid, bigint, date, integer, text) from public, anon;
grant execute on function public.eva_lsx_minimum_invoice_setup(uuid, bigint, date, integer, text) to authenticated;

notify pgrst, 'reload schema';
commit;
