-- F3 (07/11/2026): ninguém esquece de pagar. A EVA avisa conta a pagar vencida ou vencendo em até
-- 3 dias, lendo public.eva_finance_payables (pending/approved) e as parcelas pendentes de dívida
-- (private.eva_finance_debt_installments de dívida ativa).
--
--   * public.eva_finance_payables_alerts(empresa): leitura para quem tem finance.management.read.
--     Devolve vencidas, vencendo (hoje até +3 dias) e próximas (+4 até +30 dias), com fornecedor,
--     valor e vencimento. Dia de São Paulo. SECURITY DEFINER porque lê private (dívidas); o acesso
--     é conferido no corpo; search_path vazio; EXECUTE só para authenticated.
--   * public.eva_finance_payables_alerts_tick(limit): service_role. Para cada empresa com a flag,
--     abre ou fecha o alerta da Diretoria (eva_clevel_alert_raise/resolve, o mesmo canal da F14).
--     Não envia WhatsApp nem e-mail: o envio, se a Diretoria ligar, é do ciclo de alertas dela.
--   * Flag eva.finance_payables_alerts nasce desligada; sem ela a leitura devolve enabled=false.

begin;

-- dono: Ederson (liga e desliga em Admin > Flags, por empresa)
insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.finance_payables_alerts', false)
on conflict (flag_key) do nothing;

-- Monta os três grupos. Sem grant para ninguém: só as funções abaixo (DEFINER) a chamam.
create function private.eva_finance_payables_alerts_data(p_empresa_id uuid, p_today date)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare v_result jsonb;
begin
  with items as (
    select 'payable'::text as source, p.id, coalesce(nullif(p.supplier_name, ''), 'Sem fornecedor') as supplier,
           p.description, p.amount_cents::bigint as amount_cents, p.due_date
      from public.eva_finance_payables p
     where p.empresa_id = p_empresa_id and p.status in ('pending', 'approved')
       and p.due_date <= p_today + 30
    union all
    select 'debt', i.id, d.lender_name, 'Parcela ' || i.sequence_number || ' da dívida ' || d.debt_type,
           (i.principal_due_cents + i.interest_due_cents + i.fees_due_cents)::bigint, i.due_date
      from private.eva_finance_debt_installments i
      join private.eva_finance_debts d on d.id = i.debt_id
     where d.empresa_id = p_empresa_id and d.status = 'active' and i.status = 'pending'
       and i.due_date <= p_today + 30
  ), ranked as (
    select i.*,
      case when i.due_date < p_today then 'overdue'
           when i.due_date <= p_today + 3 then 'dueSoon'
           else 'upcoming' end as bucket
    from items i
  ), numbered as (
    select r.*, row_number() over (partition by r.bucket order by r.due_date, r.amount_cents desc, r.id) as rn
    from ranked r
  ), agg as (
    select b.bucket,
      (select count(*) from ranked r where r.bucket = b.bucket) as total_count,
      (select coalesce(sum(r.amount_cents), 0) from ranked r where r.bucket = b.bucket) as total_cents,
      coalesce((select jsonb_agg(jsonb_build_object(
          'source', n.source, 'id', n.id, 'supplier', n.supplier, 'description', n.description,
          'amountCents', n.amount_cents, 'dueDate', n.due_date, 'daysToDue', n.due_date - p_today)
          order by n.rn)
        from numbered n where n.bucket = b.bucket and n.rn <= 20), '[]'::jsonb) as list
    from (values ('overdue'), ('dueSoon'), ('upcoming')) as b(bucket)
  )
  select jsonb_object_agg(a.bucket,
           jsonb_build_object('count', a.total_count, 'totalCents', a.total_cents, 'items', a.list))
    into v_result from agg a;
  return v_result;
end $$;
revoke all on function private.eva_finance_payables_alerts_data(uuid, date) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): lê as parcelas de dívida em private (sem USAGE para authenticated);
-- o ator é conferido no corpo (finance.management.read da empresa), search_path vazio, sem GRANT a anon.
create function public.eva_finance_payables_alerts(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_user uuid := auth.uid();
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
begin
  if v_user is null or not private.eva_has_capability(p_empresa_id, v_user, 'finance.management.read') then
    raise exception 'Sem acesso financeiro' using errcode = '42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id, 'eva.finance_payables_alerts') then
    return jsonb_build_object('enabled', false);
  end if;
  return jsonb_build_object('enabled', true, 'today', v_today)
    || private.eva_finance_payables_alerts_data(p_empresa_id, v_today);
end $$;
revoke all on function public.eva_finance_payables_alerts(uuid) from public, anon;
grant execute on function public.eva_finance_payables_alerts(uuid) to authenticated;

-- SECURITY DEFINER (justificativa): lê flags e dívidas em private e grava o alerta da Diretoria;
-- só service_role (conferido no corpo e no GRANT), search_path vazio.
create function public.eva_finance_payables_alerts_tick(p_limit integer default 50)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_emp record; v_data jsonb; v_late bigint; v_soon bigint; v_late_c bigint; v_soon_c bigint;
  v_raised integer := 0; v_resolved integer := 0; v_label text; v_key text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit not between 1 and 500 then
    raise exception 'payables_alerts_invalid' using errcode = '22023';
  end if;
  for v_emp in
    select e.id from public.crm_empresas e
     where e.active and private.eva_patient_plan_flag(e.id, 'eva.finance_payables_alerts')
     order by e.id limit p_limit
  loop
    v_data := private.eva_finance_payables_alerts_data(v_emp.id, v_today);
    v_late := (v_data->'overdue'->>'count')::bigint;  v_late_c := (v_data->'overdue'->>'totalCents')::bigint;
    v_soon := (v_data->'dueSoon'->>'count')::bigint;  v_soon_c := (v_data->'dueSoon'->>'totalCents')::bigint;
    v_key := 'finance:contas_pagar:' || v_emp.id::text;
    if v_late + v_soon > 0 then
      v_label := 'Contas a pagar: ' || v_late || ' vencida(s) (R$ '
        || replace(to_char(v_late_c / 100.0, 'FM999999990.00'), '.', ',')
        || ') e ' || v_soon || ' vencendo em 3 dias (R$ '
        || replace(to_char(v_soon_c / 100.0, 'FM999999990.00'), '.', ',') || ')';
      perform public.eva_clevel_alert_raise(v_key, v_label);
      v_raised := v_raised + 1;
    else
      perform public.eva_clevel_alert_resolve(v_key);
      v_resolved := v_resolved + 1;
    end if;
  end loop;
  return jsonb_build_object('raised', v_raised, 'resolved', v_resolved, 'today', v_today, 'externalEffects', false);
end $$;
revoke all on function public.eva_finance_payables_alerts_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_finance_payables_alerts_tick(integer) to service_role;

commit;
