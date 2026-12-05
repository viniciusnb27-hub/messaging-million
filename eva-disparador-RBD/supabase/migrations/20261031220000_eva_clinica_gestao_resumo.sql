-- Gestão da MobiMedical para o dono/diretoria (tela /clinica): leitura única, só contagens e valores.
-- Frente 45-1. Aditiva: uma função nova de leitura; nenhuma tabela, flag, provedor ou envio.
--
-- Reaproveita, sem regra financeira nova: private.eva_franchise_company_covered_lives e
-- private.eva_revenda_contract_covered_lives (vidas), as referências aprovadas de imposto e de custo
-- LSX por vida (private.eva_franchise_*_references, ex.: "De 0 a 499 vidas R$ 6,90") e a mesma conta
-- do extrato de participação (public.eva_revenda_share_statement: 30% x (recebido - imposto - LSX),
-- linha congelada quando existe). Margem = receita - custo LSX - repasse (antes de imposto).
-- Funil: eventos do eva_event_ledger (registration.completed, trial.started) e pagamentos
-- confirmados, por origem do lead (crm_lead_origins: source, canal, utm_source). Sem nome, CPF,
-- telefone ou e-mail no retorno.
--
-- SECURITY DEFINER (justificativa): lê tabelas do schema private (referências, lançamentos
-- congelados) e o ledger, que o papel authenticated não alcança. Autoriza por dentro com o mesmo
-- critério da Diretoria/Financeiro (private.eva_finance_can_view_reports: C-level ou leitura
-- gerencial/relatórios de finanças). search_path vazio; EXECUTE só para authenticated.
begin;

create function public.eva_clinica_gestao_resumo(p_empresa uuid, p_mes date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_month date;
  v_start timestamptz;
  v_end timestamptz;
  v_ref_day date;
  v_lives integer;
  v_lives_prev integer;
  v_lives_now integer;
  v_cost_per_life bigint;
  v_lsx_version text;
  v_lsx_tier text;
  v_received bigint := 0;
  v_share bigint := 0;
  v_share_frozen bigint := 0;
  v_pending integer := 0;
  v_units jsonb;
  v_origins jsonb;
  v_funnel jsonb;
begin
  if auth.uid() is null or p_empresa is null
     or not coalesce(private.eva_finance_can_view_reports(p_empresa), false) then
    raise exception 'clinica_gestao_sem_acesso' using errcode = '42501';
  end if;

  v_month := coalesce(p_mes, date_trunc('month', now() at time zone 'America/Sao_Paulo')::date);
  if date_trunc('month', v_month)::date <> v_month then
    raise exception 'clinica_gestao_mes_invalido' using errcode = '22023';
  end if;
  v_start := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';
  v_ref_day := least((now() at time zone 'America/Sao_Paulo')::date, (v_month + interval '1 month - 1 day')::date);

  -- Vidas: o mesmo critério da função do Financeiro (contrato ativo e sem cancelamento) nos dois
  -- pontos. Em um instante t do passado: contrato iniciado antes de t e ainda ativo sem
  -- cancelamento, ou cancelado depois de t. Suspenso e concluído ficam fora nos dois pontos
  -- (não há data de fim confiável), para a variação comparar a mesma coisa.
  v_lives_now := private.eva_franchise_company_covered_lives(p_empresa);
  if v_end > now() then
    v_lives := v_lives_now;
  else
    select coalesce(sum(greatest(coalesce(l.lives, 0), 0)), 0)::integer into v_lives
      from public.eva_finance_contracts c
      cross join lateral private.eva_revenda_contract_covered_lives(c.id) l
     where c.empresa_id = p_empresa and c.status in ('active', 'cancelled')
       and coalesce(c.activated_at, c.created_at) < v_end
       and ((c.status = 'active' and c.cancelled_at is null) or c.cancelled_at >= v_end);
  end if;
  select coalesce(sum(greatest(coalesce(l.lives, 0), 0)), 0)::integer into v_lives_prev
    from public.eva_finance_contracts c
    cross join lateral private.eva_revenda_contract_covered_lives(c.id) l
   where c.empresa_id = p_empresa and c.status in ('active', 'cancelled')
     and coalesce(c.activated_at, c.created_at) < v_start
     and ((c.status = 'active' and c.cancelled_at is null) or c.cancelled_at >= v_start);

  select r.cost_per_life_cents, r.version, r.tier_code
    into v_cost_per_life, v_lsx_version, v_lsx_tier
    from private.eva_franchise_lsx_cost_references r
   where r.empresa_id = p_empresa and r.effective_from <= v_ref_day
     and (r.effective_until is null or r.effective_until > v_ref_day)
     and r.min_lives <= v_lives and (r.max_lives is null or v_lives <= r.max_lives)
   order by r.effective_from desc, r.created_at desc limit 1;

  -- Recebimentos confirmados do mês e participação (mesma conta e mesmas travas do extrato e do
  -- accrue: unidade franquia ativa com 30%; faixa LSX pelas vidas atuais da empresa). A linha
  -- congelada vale sempre que existir.
  with receipts as (
    select r.payment_id, c.business_unit_id, r.gross_amount_cents as received_cents,
           ((coalesce(p.paid_at, r.available_at)) at time zone 'America/Sao_Paulo')::date as paid_on,
           lives.lives, (u.id is not null) as is_franchise
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id = c.id and r.empresa_id = p_empresa
      join public.eva_finance_payments p on p.id = r.payment_id
      cross join lateral private.eva_revenda_contract_covered_lives(c.id) lives
      left join private.eva_business_units u
        on u.id = c.business_unit_id and u.empresa_id = p_empresa and u.unit_type = 'franchise_external'
       and u.active and u.external_share_bps = 3000
     where c.empresa_id = p_empresa and r.status = 'available' and r.reversed_at is null
       and p.status = 'confirmed'
       and coalesce(p.paid_at, r.available_at) >= v_start and coalesce(p.paid_at, r.available_at) < v_end
  ), priced as (
    select rc.*, entry.id as entry_id, entry.share_cents as entry_share, tax.rate_bps, lsx.cost_per_life_cents
      from receipts rc
      left join private.eva_franchise_share_entries entry
        on entry.business_unit_id = rc.business_unit_id and entry.payment_id = rc.payment_id
      left join lateral (select t.rate_bps from private.eva_franchise_tax_references t
         where t.empresa_id = p_empresa and t.effective_from <= rc.paid_on
         order by t.effective_from desc limit 1) tax on true
      left join lateral (select l.cost_per_life_cents from private.eva_franchise_lsx_cost_references l
         where l.empresa_id = p_empresa and l.effective_from <= rc.paid_on
           and (l.effective_until is null or l.effective_until > rc.paid_on)
           and l.min_lives <= v_lives_now and (l.max_lives is null or v_lives_now <= l.max_lives)
         order by l.effective_from desc, l.created_at desc limit 1) lsx on true
  ), shared as (
    select pr.*,
      case when pr.entry_id is not null then pr.entry_share
        when not pr.is_franchise then null
        when coalesce(pr.lives, 0) > 0 and pr.rate_bps is not null and pr.cost_per_life_cents is not null
          then round(greatest(pr.received_cents
                 - round(pr.received_cents * pr.rate_bps / 10000.0)::bigint
                 - pr.lives::bigint * pr.cost_per_life_cents, 0) * 3000 / 10000.0)::bigint
      end as share_cents
      from priced pr
  )
  select coalesce(sum(received_cents), 0), coalesce(sum(share_cents), 0),
         coalesce(sum(share_cents) filter (where entry_id is not null), 0),
         (count(*) filter (where is_franchise and share_cents is null))::integer
    into v_received, v_share, v_share_frozen, v_pending
    from shared;

  -- Por franquia/revenda. "Pagantes" = clientes com a 1ª compra no mês (o primeiro pagamento
  -- confirmado do cliente, em qualquer contrato, cai no mês); mensalidade de cliente antigo não
  -- conta. Conversão = leads recebidos no mês pela equipe da unidade que fizeram a 1ª compra no
  -- mês ÷ esses leads (nunca passa de 100%). Só membros ativos da equipe.
  with units as (
    select u.id, u.name, u.code, u.source_commercial_team_id
      from private.eva_business_units u
     where u.empresa_id = p_empresa and u.unit_type = 'franchise_external' and u.active
  ), contract_lives as (
    select c.business_unit_id, sum(greatest(coalesce(l.lives, 0), 0))::integer as lives
      from public.eva_finance_contracts c
      cross join lateral private.eva_revenda_contract_covered_lives(c.id) l
     where c.empresa_id = p_empresa and c.status = 'active' and c.cancelled_at is null
       and c.business_unit_id is not null
     group by c.business_unit_id
  ), pag_mes as (
    select c.business_unit_id, coalesce(c.source_lead_id, c.customer_id) as cliente,
           r.gross_amount_cents
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id = c.id and r.empresa_id = p_empresa
      join public.eva_finance_payments p on p.id = r.payment_id
     where c.empresa_id = p_empresa
       and r.status = 'available' and r.reversed_at is null and p.status = 'confirmed'
       and coalesce(p.paid_at, r.available_at) >= v_start and coalesce(p.paid_at, r.available_at) < v_end
  ), primeira as (
    select coalesce(c.source_lead_id, c.customer_id) as cliente
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id = c.id and r.empresa_id = p_empresa
      join public.eva_finance_payments p on p.id = r.payment_id
     where c.empresa_id = p_empresa
       and r.status = 'available' and r.reversed_at is null and p.status = 'confirmed'
       and coalesce(c.source_lead_id, c.customer_id) in (select pm.cliente from pag_mes pm)
     group by coalesce(c.source_lead_id, c.customer_id)
    having min(coalesce(p.paid_at, r.available_at)) >= v_start
  ), paid as (
    select pm.business_unit_id, sum(pm.gross_amount_cents) as received_cents,
           count(distinct pm.cliente) filter (where f.cliente is not null) as payers
      from pag_mes pm
      left join primeira f on f.cliente = pm.cliente
     where pm.business_unit_id is not null
     group by pm.business_unit_id
  ), leads_in as (
    select distinct un.id as unit_id, l.id as lead_id
      from units un
      join public.commercial_team_members m on m.team_id = un.source_commercial_team_id and m.active
      join public.crm_leads l on l.empresa_id = p_empresa and l.assigned_seller_id = m.seller_user_id
     where l.created_at >= v_start and l.created_at < v_end
  ), leads_agg as (
    select li.unit_id, count(*) as leads, count(f.cliente) as convertidos
      from leads_in li
      left join primeira f on f.cliente = li.lead_id
     group by li.unit_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'unidadeId', un.id, 'nome', un.name, 'codigo', un.code,
      'vidas', coalesce(cl.lives, 0),
      'receitaCentavos', coalesce(pd.received_cents, 0),
      'leadsRecebidos', coalesce(la.leads, 0),
      'clientesPagantes', coalesce(pd.payers, 0),
      'conversaoPct', case when coalesce(la.leads, 0) > 0
          then round(100.0 * la.convertidos / la.leads, 1) end
    ) order by coalesce(pd.received_cents, 0) desc, un.name, un.id), '[]'::jsonb)
    into v_units
    from units un
    left join contract_lives cl on cl.business_unit_id = un.id
    left join paid pd on pd.business_unit_id = un.id
    left join leads_agg la on la.unit_id = un.id;

  -- Funil por origem (primeira origem do lead). Pré-cadastro = lead de origem "site" que entrou no
  -- mês. Plano pago = 1ª compra do lead no mês. Eventos e pagos são agregados por lead antes, e a
  -- origem só é lida para os leads do mês (entrada, evento ou 1ª compra), tudo da empresa.
  with ev_lead as (
    select e.aggregate_id as lead_id,
           bool_or(e.event_type = 'registration.completed') as cad,
           bool_or(e.event_type = 'trial.started') as gratis
      from public.eva_event_ledger e
     where e.empresa_id = p_empresa and e.aggregate_type = 'client'
       and e.event_type in ('registration.completed', 'trial.started')
       and e.occurred_at >= v_start and e.occurred_at < v_end and e.aggregate_id is not null
     group by e.aggregate_id
  ), pag_mes as (
    select distinct c.source_lead_id as lead_id
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id = c.id and r.empresa_id = p_empresa
      join public.eva_finance_payments p on p.id = r.payment_id
     where c.empresa_id = p_empresa and c.source_lead_id is not null
       and r.status = 'available' and r.reversed_at is null and p.status = 'confirmed'
       and coalesce(p.paid_at, r.available_at) >= v_start and coalesce(p.paid_at, r.available_at) < v_end
  ), pagos as (
    select c.source_lead_id as lead_id
      from public.eva_finance_contracts c
      join public.eva_finance_receivables r on r.source_contract_id = c.id and r.empresa_id = p_empresa
      join public.eva_finance_payments p on p.id = r.payment_id
     where c.empresa_id = p_empresa and c.source_lead_id in (select pm.lead_id from pag_mes pm)
       and r.status = 'available' and r.reversed_at is null and p.status = 'confirmed'
     group by c.source_lead_id
    having min(coalesce(p.paid_at, r.available_at)) >= v_start
  ), leads_mes as (
    select o.lead_id from public.crm_lead_origins o
     where o.empresa_id = p_empresa and o.first_seen_at >= v_start and o.first_seen_at < v_end
    union
    select el.lead_id from ev_lead el
    union
    select pg.lead_id from pagos pg
  ), first_origin as (
    select distinct on (o.lead_id) o.lead_id, o.source,
           nullif(btrim(coalesce(o.attribution->>'channel', '')), '') as canal,
           nullif(btrim(coalesce(o.attribution->>'utm_source', '')), '') as utm_source,
           o.first_seen_at
      from public.crm_lead_origins o
     where o.empresa_id = p_empresa and o.lead_id in (select lm.lead_id from leads_mes lm)
     order by o.lead_id, o.first_seen_at, o.created_at, o.id
  ), por_origem as (
    select fo.source, fo.canal, fo.utm_source, (fo.source ilike 'site%') as site,
      count(*) filter (where fo.first_seen_at >= v_start and fo.first_seen_at < v_end) as pre,
      count(*) filter (where el.cad) as cad,
      count(*) filter (where el.gratis) as gratis,
      count(pg.lead_id) as pago
      from first_origin fo
      left join ev_lead el on el.lead_id = fo.lead_id
      left join pagos pg on pg.lead_id = fo.lead_id
     group by fo.source, fo.canal, fo.utm_source
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'origem', po.source, 'canal', po.canal, 'utmSource', po.utm_source, 'site', po.site,
      'preCadastro', po.pre, 'cadastroPortal', po.cad, 'consultaGratis', po.gratis, 'planoPago', po.pago
    ) order by po.pre desc, po.pago desc, po.source), '[]'::jsonb),
    jsonb_build_object(
      'preCadastro', coalesce(sum(po.pre) filter (where po.site), 0),
      'cadastroPortal', coalesce(sum(po.cad) filter (where po.site), 0),
      'consultaGratis', coalesce(sum(po.gratis) filter (where po.site), 0),
      'planoPago', coalesce(sum(po.pago) filter (where po.site), 0))
    into v_origins, v_funnel
    from por_origem po;

  return jsonb_build_object(
    'empresaId', p_empresa, 'mes', v_month,
    'resultado', jsonb_build_object(
      'vidasAtivas', v_lives, 'vidasMesAnterior', v_lives_prev, 'variacaoVidas', v_lives - v_lives_prev,
      'receitaCentavos', v_received,
      'custoPorVidaCentavos', v_cost_per_life,
      'custoLsxCentavos', case when v_cost_per_life is null then null else v_lives::bigint * v_cost_per_life end,
      'referenciaLsx', case when v_lsx_version is null then null else v_lsx_version || ' / ' || v_lsx_tier end,
      'repasseCentavos', v_share, 'repasseCongeladoCentavos', v_share_frozen,
      'repasseLinhasSemBase', v_pending, 'repasseBps', 3000,
      'margemCentavos', case when v_cost_per_life is null then null
        else v_received - v_lives::bigint * v_cost_per_life - v_share end),
    'funil', v_funnel, 'porOrigem', v_origins, 'porUnidade', v_units,
    'somenteLeitura', true, 'externalEffects', false);
end;
$$;

revoke all on function public.eva_clinica_gestao_resumo(uuid, date) from public, anon, service_role;
grant execute on function public.eva_clinica_gestao_resumo(uuid, date) to authenticated;

commit;
