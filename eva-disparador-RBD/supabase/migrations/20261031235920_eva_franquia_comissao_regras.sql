-- Trem 47 / F8: comissão da franquia pelas regras do dono (I2, 29/10).
--
-- Base mantida (documentada): a comissão do vendedor é 1 mensalidade do plano
-- vendido (100% = 10000 bps), contada só quando a 1ª cobrança foi paga, em 3
-- parcelas mensais a partir do mês do pagamento (anual à vista: 1 parcela de
-- bruto/12). Parcela que vence no mês do cancelamento ou depois é cancelada. Multa
-- de cancelamento nunca gera comissão; pós-pago conta sem exigir valor cheio.
-- Isso é o que private.eva_revenda_seller_commission já faz hoje.
--
-- O que muda aqui (só na leitura nova, atrás de eva.franquia_comissao_regras):
--   * percentual por franquia (private.eva_franquia_parametros.comissao_bps);
--   * CLT: comissão só sobre a produção do mês ACIMA do gatilho da franquia
--     (gatilho_clt_cents, padrão R$ 5.000), não mais sobre a meta individual;
--   * indicador PJ/MEI: mesma comissão, sem gatilho e sem salário;
--   * sem tipo de contrato: 0 e status "tipo_contrato_pendente".
-- A franquia recebe 30% do lucro (receita − imposto − LSX): já existe em
-- eva_revenda_share_statement / eva_franchise_accrue_share_for_payment (3000 bps),
-- não muda. A EVA calcula e mostra; quem paga o funcionário é a franquia.
--
-- Regra de 200% (beneficiário "franquia", 6 meses) NÃO existe mais: é desativada
-- quando a empresa liga eva.franquia_comissao_regras (trigger em 20261031235950;
-- produção não tem nenhuma alocação usando essa regra, conferido em 29/10). A regra do vendedor (100%, 3 parcelas) fica como está.
-- A tela antiga (eva_revenda_seller_commission_statement) continua igual até a
-- flag ser ligada e a tela trocar para eva_franquia_comissao_prevista.
-- SECURITY DEFINER (justificativa): as funções leem e gravam tabelas privadas (private.eva_franquia_*,
-- eva_business_units, metas, contratos) que o usuário não lê direto; cada RPC pública confere
-- quem chama (private.eva_franquia_assert_escopo ou auth.uid()) e as de serviço só têm GRANT a service_role.
begin;

create function private.eva_franquia_comissao_calc(
  p_empresa_id uuid, p_unit private.eva_business_units, p_seller uuid, p_month date
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_rows jsonb; v_par record;
begin
  select * into v_par from private.eva_franquia_parametros_de(p_unit.id);
  with members as (
    select m.seller_user_id, m.active, m.contract_type, coalesce(pr.name, 'Sem nome') as name
      from public.commercial_team_members m
      left join public.profiles pr on pr.id = m.seller_user_id
     where m.team_id = p_unit.source_commercial_team_id and (p_seller is null or m.seller_user_id = p_seller)
  ), sales as (
    select c.id as contract_id, c.contract_number, c.seller_user_id, fr.paid_at as first_paid_at,
      date_trunc('month', fr.paid_at at time zone 'America/Sao_Paulo')::date as sale_month,
      case when c.billing_interval = 'annual' then round(c.gross_amount_cents / 12.0)::bigint
        else c.gross_amount_cents end as monthly_value,
      case when c.billing_interval = 'annual' then 1 else 3 end as installment_count,
      case when c.cancelled_at is not null
        then date_trunc('month', c.cancelled_at at time zone 'America/Sao_Paulo')::date end as cancel_month
    from public.eva_finance_contracts c
    join members mb on mb.seller_user_id = c.seller_user_id
    cross join lateral (
      select coalesce(p.paid_at, r.available_at) as paid_at, r.status, r.reversed_at,
        p.status as payment_status, p.amount_cents
      from public.eva_finance_receivables r join public.eva_finance_payments p on p.id = r.payment_id
      where r.empresa_id = p_empresa_id and r.source_contract_id = c.id
        and not private.eva_finance_payment_is_contract_fine(r.payment_id)
      order by coalesce(p.paid_at, r.available_at, r.created_at), r.id limit 1
    ) fr
    where c.empresa_id = p_empresa_id and c.business_unit_id = p_unit.id
      and ((c.billing_interval = 'monthly' and c.payment_terms = 'recurring')
        or (c.billing_interval = 'annual' and c.payment_terms = 'upfront'))
      and fr.status = 'available' and fr.reversed_at is null and fr.payment_status = 'confirmed'
      and (c.billing_mode = 'POSTPAID' or fr.amount_cents >= c.gross_amount_cents)
  ), ranked as (
    select s.*, mb.contract_type,
      coalesce(sum(s.monthly_value) over (partition by s.seller_user_id, s.sale_month
        order by s.first_paid_at, s.contract_id rows between unbounded preceding and 1 preceding), 0)::bigint
        as production_before
    from sales s join members mb on mb.seller_user_id = s.seller_user_id
  ), based as (
    select r.*,
      round(case when r.contract_type in ('PJ', 'MEI') then r.monthly_value
        when r.contract_type = 'CLT'
          then greatest(0, least(r.monthly_value, r.production_before + r.monthly_value - v_par.gatilho_clt_cents))
        else 0 end * v_par.comissao_bps / 10000.0)::bigint as commission_cents
    from ranked r
  ), installments as (
    select b.*, k as installment_number, (b.sale_month + make_interval(months => k - 1))::date as due_month,
      (case when k < b.installment_count then b.commission_cents / b.installment_count
        else b.commission_cents - (b.commission_cents / b.installment_count) * (b.installment_count - 1) end)::bigint
        as amount_cents
    from based b cross join lateral generate_series(1, b.installment_count) k
    where b.commission_cents > 0
  ), statused as (
    select i.*,
      case when i.cancel_month is not null and i.due_month >= i.cancel_month then 'cancelada'
        when i.due_month = p_month then 'a_receber_no_mes'
        when i.due_month > p_month then 'prevista'
        else 'passada' end as status
    from installments i
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'userId', mb.seller_user_id, 'nome', mb.name, 'ativo', mb.active, 'tipoContrato', mb.contract_type,
    'indicador', mb.contract_type in ('PJ', 'MEI'),
    'gatilhoCents', case when mb.contract_type = 'CLT' then v_par.gatilho_clt_cents end,
    'producaoCents', (select coalesce(sum(s.monthly_value), 0)::bigint from sales s
      where s.seller_user_id = mb.seller_user_id and s.sale_month = p_month),
    'vendasPagasNoMes', (select count(*) from sales s
      where s.seller_user_id = mb.seller_user_id and s.sale_month = p_month),
    'comissaoDoMesCents', (select coalesce(sum(st.amount_cents), 0)::bigint from statused st
      where st.seller_user_id = mb.seller_user_id and st.status = 'a_receber_no_mes'),
    'comissaoPrevistaCents', (select coalesce(sum(st.amount_cents), 0)::bigint from statused st
      where st.seller_user_id = mb.seller_user_id and st.status = 'prevista'),
    'canceladaNoMesCents', (select coalesce(sum(st.amount_cents), 0)::bigint from statused st
      where st.seller_user_id = mb.seller_user_id and st.status = 'cancelada' and st.due_month = p_month),
    'status', case when mb.contract_type is null then 'tipo_contrato_pendente' else 'ok' end,
    'parcelas', (select coalesce(jsonb_agg(jsonb_build_object(
        'contractId', st.contract_id, 'contractNumber', st.contract_number, 'mesVenda', st.sale_month,
        'parcela', st.installment_number, 'deParcelas', st.installment_count,
        'valorCents', st.amount_cents, 'mesVencimento', st.due_month, 'status', st.status)
        order by st.due_month, st.contract_id, st.installment_number), '[]'::jsonb)
      from statused st where st.seller_user_id = mb.seller_user_id
        and (st.due_month = p_month or st.status = 'prevista'))
  ) order by mb.active desc, mb.name, mb.seller_user_id), '[]'::jsonb) into v_rows
  from members mb;
  return v_rows;
end; $$;

-- Comissão prevista (só mostra; não paga, não lança, não credita).
-- Diretoria: qualquer unidade; supervisor: a própria unidade inteira; vendedor: só a dele.
create function public.eva_franquia_comissao_prevista(
  p_empresa_id uuid, p_business_unit_id uuid default null, p_period_month date default null
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_actor uuid; v_escopo text; v_unit_id uuid; v_unit private.eva_business_units;
  v_month date; v_rows jsonb; v_par record;
begin
  if not private.eva_chips_flag(p_empresa_id, 'eva.franquia_comissao_regras') then
    return jsonb_build_object('enabled', false, 'externalEffects', false);
  end if;
  v_month := coalesce(p_period_month, date_trunc('month', now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month', v_month)::date <> v_month then
    raise exception 'franquia_periodo_invalido' using errcode = '22023';
  end if;
  select a.actor, a.escopo, a.unit_id into v_actor, v_escopo, v_unit_id
    from private.eva_franquia_assert_escopo(p_empresa_id, p_business_unit_id, false) a;
  select * into v_unit from private.eva_business_units u where u.id = v_unit_id;
  select * into v_par from private.eva_franquia_parametros_de(v_unit_id);
  v_rows := private.eva_franquia_comissao_calc(p_empresa_id, v_unit,
    case when v_escopo = 'vendedor' then v_actor end, v_month);
  return jsonb_build_object('enabled', true, 'businessUnitId', v_unit.id, 'periodMonth', v_month,
    'escopo', v_escopo, 'pagador', 'franquia',
    'regra', jsonb_build_object('comissaoBps', v_par.comissao_bps, 'gatilhoCltCents', v_par.gatilho_clt_cents,
      'base', 'uma_mensalidade_em_3_parcelas', 'participacaoFranquiaBps', 3000),
    'vendedores', v_rows,
    'totais', jsonb_build_object(
      'comissaoDoMesCents', (select coalesce(sum((s->>'comissaoDoMesCents')::bigint), 0) from jsonb_array_elements(v_rows) s),
      'comissaoPrevistaCents', (select coalesce(sum((s->>'comissaoPrevistaCents')::bigint), 0) from jsonb_array_elements(v_rows) s)),
    'mode', 'preview', 'externalEffects', false);
end; $$;

revoke all on function private.eva_franquia_comissao_calc(uuid, private.eva_business_units, uuid, date) from public, anon, authenticated, service_role;
revoke all on function public.eva_franquia_comissao_prevista(uuid, uuid, date) from public, anon, service_role;
grant execute on function public.eva_franquia_comissao_prevista(uuid, uuid, date) to authenticated;

notify pgrst, 'reload schema';
commit;
