-- Noite N4 (itens 11, 12, 14 e 15 da rodada da noite): caixa e cobrança.
--
-- Reaproveita o que já existe e só fecha as lacunas:
--
-- 11. Régua de cobrança (20261025150000 + 20261026650000, flag eva.billing_dunning desligada):
--     D-3, D0 (2ª via), D+1, D+3 e aviso antes da suspensão já existem; a suspensão já é a da
--     carência do status (vencimento mais antigo + 10 dias, 20261026490000). Falta aqui:
--       * nunca cobrar quem tem status CANCELADO, CORTESIA, DEGUSTACAO ou DEPENDENTE: o claim
--         cancela o passo (skip_reason client_status_excluded) e grava no histórico;
--       * o padrão de suspend_after_days (cobranças sem período do plano) passa de 5 para 10,
--         igual à carência decidida pelo dono.
-- 12. Conciliação diária Asaas × contratos × LSX (flag eva.finance_daily_reconciliation,
--     desligada). A perna Asaas × EVA já existe (20261024270100, relatório diário); aqui entram
--     contratos e LSX e um relatório único do dia, montado na abertura (a partir das 6h de São
--     Paulo) pelo agendador (job RPC eva-finance-daily-reconciliation, também desligado). Cada
--     tipo de divergência abre um alerta em eva_data_quality_issues (um por tipo e por dia).
--     Só leitura dos dados; nenhuma chamada ao Asaas ou à LSX.
-- 14. Comissão da franquia: a conta (30% de recebido − imposto − LSX; anual desconta 12 meses)
--     e o extrato por revenda já existem (20261017000100, 20261019130200, 20261026751000).
--     Aqui: eva_franchise_month_statements, o extrato de todas as revendas do mês para a
--     Diretoria, sem repasse sobre pagamento de cliente CORTESIA, DEGUSTACAO ou DEPENDENTE.
-- 15. Fechamento do mês: eva_finance_month_close_report (DRE simples a partir dos pagamentos
--     confirmados, com a DRE contábil ao lado para conferência e as linhas para o contador) e
--     eva_finance_month_close_freeze (fotografia imutável com hash, atrás da flag
--     eva.finance_month_close, desligada). A exportação CSV/PDF fica no front.
--
-- Sem segredo, sem provedor, sem cobrança, sem envio. Flags nascem desligadas.
-- dono: Diretoria (Ederson) liga e desliga eva.finance_daily_reconciliation (e o env do agendador)
-- e eva.finance_month_close pela RPC oficial de flags; desligar = flag em false.
-- SECURITY DEFINER: as funções leem o schema private (sem grant para os papéis da API); cada
-- uma confere o papel/permissão dentro e o EXECUTE fica só em quem precisa (comentado em cada).
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.finance_daily_reconciliation', false, '{}'::jsonb),
       ('eva.finance_month_close', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

-- Remenda o corpo vivo de uma função só quando o trecho aparece exatamente uma vez; dono, ACL,
-- SECURITY DEFINER, volatilidade e search_path ficam iguais.
create function private.eva_n4_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'noite_n4_patch_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'noite_n4_patch_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_n4_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- Status que nunca são cobrados (regra do dono). Sem lead ou sem status: não exclui (a régua
-- segue as outras travas). Erro na função de status: exclui (na dúvida, não cobra).
-- SECURITY DEFINER (justificativa): chamada de dentro das funções DEFINER da régua e da
-- conciliação; eva_client_status_resolve confere o papel. Sem EXECUTE para nenhum papel da API.
create function private.eva_billing_client_status_excluded(p_empresa_id uuid, p_lead_id uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
  if p_empresa_id is null or p_lead_id is null then return false; end if;
  return coalesce(public.eva_client_status_resolve(p_empresa_id, p_lead_id)->>'status', '')
    in ('CANCELADO','CORTESIA','DEGUSTACAO','DEPENDENTE');
exception when others then
  return true;
end; $$;
revoke all on function private.eva_billing_client_status_excluded(uuid, uuid) from public, anon, authenticated, service_role;

-- ── 11. Régua ───────────────────────────────────────────────────────────────────────────────
alter table private.eva_billing_dunning_settings alter column suspend_after_days set default 10;

select private.eva_n4_patch('public.eva_billing_dunning_claim(uuid,integer,timestamp with time zone)',
 $old$    if exists (select 1 from public.crm_contact_suppressions s$old$,
 $new$    -- 20261027190000: CANCELADO, CORTESIA, DEGUSTACAO e DEPENDENTE nunca são cobrados.
    if private.eva_billing_client_status_excluded(p_empresa_id, v_lead) then
      update private.eva_billing_dunning_messages set status='CANCELLED', skip_reason='client_status_excluded',
        destination_hash=v_hash, updated_at=pg_catalog.now() where id=m.id;
      perform private.eva_billing_history(p_empresa_id, v_lead, 'finance.installment', m.installment_id,
        'billing.dunning.skipped', jsonb_build_object('messageId',m.id,'step',m.step,'reason','client_status_excluded'));
      v_skipped := v_skipped + 1;
      continue;
    end if;

    if exists (select 1 from public.crm_contact_suppressions s$new$);

-- ── Leitura financeira da Diretoria ─────────────────────────────────────────────────────────
-- Financeiro da empresa (admin, eva_finance, eva_finance_read), membro c_level ativo ou quem tem
-- a capacidade finance.dre.read. Sem EXECUTE para os papéis da API.
create function private.eva_n4_finance_reader(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_empresa_id is not null and auth.uid() is not null and (
    private.eva_finance_can_access(p_empresa_id, false)
    or private.eva_has_capability(p_empresa_id, auth.uid(), 'finance.dre.read')
    or (private.eva_profile_is_active(auth.uid()) and exists (
      select 1 from public.crm_empresa_members m
       where m.empresa_id=p_empresa_id and m.user_id=auth.uid() and m.active and m.role='c_level')));
$$;
revoke all on function private.eva_n4_finance_reader(uuid) from public, anon, authenticated, service_role;

create function private.eva_n4_finance_writer(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
  select p_empresa_id is not null and auth.uid() is not null and (
    private.eva_finance_can_access(p_empresa_id, true)
    or (private.eva_profile_is_active(auth.uid()) and exists (
      select 1 from public.crm_empresa_members m
       where m.empresa_id=p_empresa_id and m.user_id=auth.uid() and m.active and m.role='c_level')));
$$;
revoke all on function private.eva_n4_finance_writer(uuid) from public, anon, authenticated, service_role;

-- ── 12. Conciliação diária Asaas × contratos × LSX ─────────────────────────────────────────
create table private.eva_finance_daily_reconciliations (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  report_date date not null,
  summary jsonb not null,
  items jsonb not null default '[]'::jsonb,
  alerts_opened integer not null default 0 check (alerts_opened >= 0),
  generated_at timestamptz not null default now(),
  unique (empresa_id, report_date)
);
alter table private.eva_finance_daily_reconciliations enable row level security;
revoke all on private.eva_finance_daily_reconciliations from public, anon, authenticated, service_role;
create policy eva_finance_daily_reconciliations_finance_read on private.eva_finance_daily_reconciliations
  for select to authenticated using ((select private.eva_n4_finance_reader(empresa_id)));
create policy eva_finance_daily_reconciliations_service_write on private.eva_finance_daily_reconciliations
  for all to service_role using (true) with check (true);

-- Rótulo, gravidade e ação de cada divergência (textos para o alerta, em PT-BR simples).
create function private.eva_finance_daily_reconciliation_codes()
returns table(code text, severity text, label text, action text)
language sql immutable set search_path='' as $$
  values
  ('asaas_divergence','ERROR','Pagamentos do Asaas sem baixa na Eva (ontem)',
   'Abrir a conciliação do Asaas de ontem e conferir cada pagamento.'),
  ('asaas_reconciliation_not_running','WARNING','Conciliação do Asaas não rodou ontem',
   'Conferir o modo da conciliação do Asaas no worker.'),
  ('payment_confirmed_installment_open','ERROR','Pago no Asaas, mas a parcela continua em aberto',
   'Conferir a baixa da parcela; o cliente pode estar sendo cobrado de novo.'),
  ('installment_paid_without_payment','WARNING','Parcela marcada como paga sem pagamento confirmado',
   'Conferir quem deu baixa e anexar o comprovante.'),
  ('charge_open_excluded_status','BLOCKING','Cobrança em aberto para cliente que não paga (cancelado, cortesia, degustação ou dependente)',
   'Cancelar a cobrança no Asaas pelo fluxo do financeiro.'),
  ('charge_open_cancelled_contract','ERROR','Cobrança no Asaas ainda viva para contrato cancelado',
   'Cancelar a cobrança no Asaas pelo fluxo do financeiro.'),
  ('payment_from_excluded_status','ERROR','Pagamento recebido de cliente cortesia, degustação ou dependente',
   'Conferir o status do cliente; não gera repasse nem nota até a correção.'),
  ('lsx_access_without_paying','ERROR','Acesso liberado na LSX para cliente suspenso, cancelado ou sem plano',
   'Conferir a sincronização da LSX do cliente.'),
  ('lsx_access_unconfirmed','WARNING','Cliente sem plano ativo e sem confirmação de inativação na LSX',
   'Conferir na LSX se o acesso está inativo.'),
  ('lsx_paying_without_access','ERROR','Cliente pagante sem acesso confirmado na LSX',
   'Conferir o cadastro e a sincronização da LSX do cliente.'),
  ('lsx_sync_stuck','WARNING','Sincronização com a LSX sem resposta há mais de 2 horas',
   'Conferir o worker da LSX e reenviar.')
$$;
revoke all on function private.eva_finance_daily_reconciliation_codes() from public, anon, authenticated, service_role;

-- Monta o relatório do dia p_date (São Paulo). Só ids nos itens: nenhum nome, CPF ou telefone.
-- SECURITY DEFINER (justificativa): lê o schema private (syncs LSX, mapa de status, conciliação
-- Asaas). Sem EXECUTE para nenhum papel da API; quem chama é o tick (service_role).
create function private.eva_finance_daily_reconciliation_build(p_empresa_id uuid, p_date date, p_at timestamptz)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_items jsonb;
  v_counts jsonb;
  v_asaas_div integer;
  v_asaas_rows integer;
  v_open integer;
  v_paid_count integer;
  v_paid_cents bigint;
  v_y_start timestamptz := (p_date - 1)::timestamp at time zone 'America/Sao_Paulo';
  v_y_end timestamptz := p_date::timestamp at time zone 'America/Sao_Paulo';
begin
  select count(*), coalesce(sum(coalesce((d.summary->>'divergences')::integer,0)),0)
    into v_asaas_rows, v_asaas_div
    from private.eva_finance_asaas_reconciliation_daily d
   where d.empresa_id=p_empresa_id and d.report_date=p_date-1;

  with clients as materialized (
    select distinct x.lead_id from (
      select coalesce(c.source_lead_id, cu.source_lead_id) as lead_id
        from public.eva_finance_contracts c
        left join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id
       where c.empresa_id=p_empresa_id and c.status<>'draft'
      union
      select b.client_id from public.eva_clinic_provider_bindings b
       where b.empresa_id=p_empresa_id and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE'
    ) x
    where x.lead_id is not null
    limit 20000
  ), st as materialized (
    select cl.lead_id, r.v->>'status' as status, (r.v->>'statusSince')::timestamptz as since
      from clients cl
      cross join lateral (select public.eva_client_status_resolve(p_empresa_id, cl.lead_id) as v) r
  ), contract_lead as materialized (
    select c.id as contract_id, c.status as contract_status, c.cancelled_at,
           coalesce(c.source_lead_id, cu.source_lead_id) as lead_id
      from public.eva_finance_contracts c
      left join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id
     where c.empresa_id=p_empresa_id and c.status<>'draft'
  ), last_sync as materialized (
    select distinct on (s.client_id) s.client_id, s.status, s.financial_state->>'financialStatus' as fin
      from private.eva_clinic_financial_syncs s
     where s.empresa_id=p_empresa_id and s.status in ('VERIFIED','SUPERSEDED')
     order by s.client_id, s.updated_at desc
  ), found as (
    -- Pago e parcela aberta.
    select 'payment_confirmed_installment_open'::text as code, p.id as payment_id, i.id as installment_id,
           i.contract_id, null::uuid as client_id
      from public.eva_finance_payments p
      join public.eva_finance_installments i on i.id=p.installment_id and i.empresa_id=p.empresa_id
     where p.empresa_id=p_empresa_id and p.status='confirmed' and p.reversed_at is null
       and i.status in ('pending','overdue') and p.paid_at < p_at - interval '1 hour'
    union all
    -- Parcela paga sem pagamento (só as mexidas na última semana, para não repetir o legado).
    select 'installment_paid_without_payment', null, i.id, i.contract_id, null
      from public.eva_finance_installments i
     where i.empresa_id=p_empresa_id and i.status='paid' and i.updated_at >= p_at - interval '7 days'
       and not exists (select 1 from public.eva_finance_payments p
                        where p.installment_id=i.id and p.status='confirmed')
    union all
    -- Cobrança aberta para quem não paga.
    select 'charge_open_excluded_status', null, i.id, i.contract_id, cl.lead_id
      from public.eva_finance_installments i
      join contract_lead cl on cl.contract_id=i.contract_id
      join st on st.lead_id=cl.lead_id
     where i.empresa_id=p_empresa_id and i.status in ('pending','overdue','partial')
       and st.status in ('CANCELADO','CORTESIA','DEGUSTACAO','DEPENDENTE')
    union all
    -- Cobrança viva no Asaas para contrato cancelado.
    select 'charge_open_cancelled_contract', null, i.id, i.contract_id, cl.lead_id
      from public.eva_finance_installments i
      join contract_lead cl on cl.contract_id=i.contract_id
     where i.empresa_id=p_empresa_id and i.status in ('pending','overdue','partial')
       and i.external_charge_id is not null
       and (cl.contract_status='cancelled' or cl.cancelled_at is not null)
    union all
    -- Pagamento de ontem vindo de quem não paga.
    select 'payment_from_excluded_status', p.id, i.id, i.contract_id, cl.lead_id
      from public.eva_finance_payments p
      join public.eva_finance_installments i on i.id=p.installment_id and i.empresa_id=p.empresa_id
      join contract_lead cl on cl.contract_id=i.contract_id
      join st on st.lead_id=cl.lead_id
     where p.empresa_id=p_empresa_id and p.status='confirmed' and p.reversed_at is null
       and p.paid_at >= v_y_start and p.paid_at < v_y_end
       and st.status in ('CORTESIA','DEGUSTACAO','DEPENDENTE')
    union all
    -- LSX ativa para status inativo no mapa.
    select case when ls.fin='PAGANTE' then 'lsx_access_without_paying' else 'lsx_access_unconfirmed' end,
           null, null, null, b.client_id
      from public.eva_clinic_provider_bindings b
      join st on st.lead_id=b.client_id
      join private.eva_client_status_lsx_map mp on mp.status=st.status and not mp.lsx_active
      left join last_sync ls on ls.client_id=b.client_id
     where b.empresa_id=p_empresa_id and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE'
       and (ls.client_id is null or ls.fin='PAGANTE')
       and coalesce(st.since, p_at) < p_at - interval '2 hours'
    union all
    -- Pagante sem acesso confirmado na LSX.
    select 'lsx_paying_without_access', null, null, null, st.lead_id
      from st
      left join public.eva_clinic_provider_bindings b on b.empresa_id=p_empresa_id and b.client_id=st.lead_id
        and b.provider_key='MOBIMEDICAL' and b.status='ACTIVE'
      left join last_sync ls on ls.client_id=st.lead_id
     where st.status='PAGANTE' and coalesce(st.since, p_at) < p_at - interval '2 hours'
       and (b.id is null or ls.fin in ('ATRASADO','CANCELADO'))
    union all
    -- Sync presa.
    select 'lsx_sync_stuck', null, null, null, s.client_id
      from private.eva_clinic_financial_syncs s
     where s.empresa_id=p_empresa_id and s.status in ('CLAIMED','UNKNOWN') and s.updated_at < p_at - interval '2 hours'
  ), all_found as (
    select f.code, f.payment_id, f.installment_id, f.contract_id, f.client_id from found f
    union all
    select 'asaas_divergence', null, null, null, null from generate_series(1, v_asaas_div)
    union all
    select 'asaas_reconciliation_not_running', null, null, null, null
     where v_asaas_rows=0 and exists (
       select 1 from public.eva_finance_payments p
        where p.empresa_id=p_empresa_id and p.provider='asaas' and p.paid_at >= p_at - interval '7 days')
  )
  select
    coalesce((select jsonb_object_agg(g.code, g.n) from (
      select af.code, count(*) as n from all_found af group by af.code) g), '{}'::jsonb),
    coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'code', s.code, 'severity', k.severity, 'paymentId', s.payment_id, 'installmentId', s.installment_id,
        'contractId', s.contract_id, 'clientId', s.client_id)) order by s.code, s.contract_id, s.installment_id, s.client_id)
      from (select * from all_found af where af.code not in ('asaas_divergence','asaas_reconciliation_not_running')
            order by af.code limit 500) s
      join private.eva_finance_daily_reconciliation_codes() k on k.code=s.code), '[]'::jsonb)
  into v_counts, v_items;

  select count(*) into v_open from public.eva_finance_installments i
   where i.empresa_id=p_empresa_id and i.status in ('pending','overdue','partial');
  select count(*), coalesce(sum(p.amount_cents),0) into v_paid_count, v_paid_cents
    from public.eva_finance_payments p
   where p.empresa_id=p_empresa_id and p.status='confirmed' and p.reversed_at is null
     and p.paid_at >= v_y_start and p.paid_at < v_y_end;

  return jsonb_build_object(
    'reportDate', pg_catalog.to_char(p_date,'YYYY-MM-DD'),
    'counts', v_counts,
    'divergences', coalesce((select sum(value::integer) from jsonb_each_text(v_counts)),0),
    'asaasYesterday', jsonb_build_object('reports', v_asaas_rows, 'divergences', v_asaas_div),
    'openInstallments', v_open,
    'paidYesterday', jsonb_build_object('count', v_paid_count, 'amountCents', v_paid_cents),
    'items', v_items);
end; $$;
revoke all on function private.eva_finance_daily_reconciliation_build(uuid, date, timestamptz) from public, anon, authenticated, service_role;

-- Abertura do dia: uma vez por empresa e por dia, a partir das 6h (São Paulo), só para empresa
-- com a flag ligada. Um alerta por tipo de divergência e por dia.
-- SECURITY DEFINER (justificativa): grava no schema private e em eva_data_quality_issues;
-- EXECUTE só para service_role (o agendador) e o corpo recusa qualquer outro papel.
create function public.eva_finance_daily_reconciliation_tick(p_limit integer default 20, p_at timestamptz default now())
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_hour integer := extract(hour from (p_at at time zone 'America/Sao_Paulo'))::integer;
  e record;
  k record;
  v_report jsonb;
  v_id uuid;
  v_alerts integer;
  v_n integer;
  v_done jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_limit is null or p_limit not between 1 and 200 or p_at is null then
    raise exception 'finance_daily_reconciliation_invalid_input' using errcode='22023';
  end if;
  if v_hour < 6 then
    return jsonb_build_object('processed','[]'::jsonb,'reason','before_opening','externalEffects',false);
  end if;

  for e in
    select ce.id from public.crm_empresas ce
     where private.eva_chips_flag(ce.id, 'eva.finance_daily_reconciliation')
       and not exists (select 1 from private.eva_finance_daily_reconciliations r
                        where r.empresa_id=ce.id and r.report_date=v_today)
     order by ce.id
     limit p_limit
  loop
    v_report := private.eva_finance_daily_reconciliation_build(e.id, v_today, p_at);
    insert into private.eva_finance_daily_reconciliations(empresa_id, report_date, summary, items, generated_at)
    values (e.id, v_today, v_report - 'items', v_report->'items', pg_catalog.now())
    on conflict (empresa_id, report_date) do nothing
    returning id into v_id;
    continue when v_id is null;

    v_alerts := 0;
    for k in select c.* from private.eva_finance_daily_reconciliation_codes() c
              where coalesce((v_report#>>array['counts',c.code])::integer,0) > 0
    loop
      insert into public.eva_data_quality_issues(empresa_id, entity_type, entity_id, issue_code, severity, evidence)
      values (e.id, 'finance.daily_reconciliation', v_id, 'finance_recon_'||k.code, k.severity,
        jsonb_build_object('reportDate', v_report->>'reportDate', 'label', k.label, 'action', k.action,
          'count', (v_report#>>array['counts',k.code])::integer,
          'sample', coalesce((select jsonb_agg(it) from (
              select it from jsonb_array_elements(v_report->'items') it where it->>'code'=k.code limit 20) s), '[]'::jsonb),
          'externalEffects', false))
      on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
      get diagnostics v_n = row_count;
      v_alerts := v_alerts + v_n;
    end loop;
    update private.eva_finance_daily_reconciliations set alerts_opened=v_alerts where id=v_id;

    insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
    values (e.id, 'finance.daily_reconciliation', v_id, 'finance.daily_reconciliation.generated',
      jsonb_build_object('reportDate', v_report->>'reportDate', 'divergences', v_report->'divergences',
        'alertsOpened', v_alerts, 'externalEffects', false));
    v_done := v_done || jsonb_build_array(jsonb_build_object('empresaId', e.id, 'reportId', v_id,
      'divergences', v_report->'divergences', 'alertsOpened', v_alerts));
  end loop;

  return jsonb_build_object('processed', v_done, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_daily_reconciliation_tick(integer, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_finance_daily_reconciliation_tick(integer, timestamptz) to service_role;

-- Leitura do relatório do dia (Diretoria e financeiro). Sem relatório: null em report.
-- SECURITY DEFINER (justificativa): lê o schema private; autoriza dentro (financeiro, c_level
-- ou service_role). EXECUTE para authenticated e service_role.
create function public.eva_finance_daily_reconciliation_report(p_empresa_id uuid, p_date date default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_date date := coalesce(p_date, (pg_catalog.now() at time zone 'America/Sao_Paulo')::date);
  r private.eva_finance_daily_reconciliations;
begin
  if p_empresa_id is null then
    raise exception 'finance_daily_reconciliation_invalid_input' using errcode='22023';
  end if;
  if auth.role() is distinct from 'service_role' and not private.eva_n4_finance_reader(p_empresa_id) then
    raise exception 'finance_daily_reconciliation_access_denied' using errcode='42501';
  end if;
  select * into r from private.eva_finance_daily_reconciliations
   where empresa_id=p_empresa_id and report_date=v_date;
  return jsonb_build_object(
    'reportDate', pg_catalog.to_char(v_date,'YYYY-MM-DD'),
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.finance_daily_reconciliation'),
    'report', case when r.id is null then null else jsonb_build_object('id', r.id, 'generatedAt', r.generated_at,
      'summary', r.summary, 'alertsOpened', r.alerts_opened,
      'items', (select coalesce(jsonb_agg(it || jsonb_build_object('label', k.label, 'action', k.action)), '[]'::jsonb)
                  from jsonb_array_elements(r.items) it
                  join private.eva_finance_daily_reconciliation_codes() k on k.code=it->>'code')) end,
    'openAlerts', (select count(*) from public.eva_data_quality_issues q
                    where q.empresa_id=p_empresa_id and q.entity_type='finance.daily_reconciliation' and q.status='OPEN'),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_daily_reconciliation_report(uuid, date) from public, anon;
grant execute on function public.eva_finance_daily_reconciliation_report(uuid, date) to authenticated, service_role;

-- ── 14. Extrato de todas as revendas do mês ────────────────────────────────────────────────
-- Usa o extrato que já existe (public.eva_revenda_share_statement, mesma conta e mesmas
-- referências) para cada revenda ativa que o usuário pode ver, e tira do repasse o pagamento de
-- cliente CORTESIA, DEGUSTACAO ou DEPENDENTE (linha marcada excludedStatus).
-- SECURITY DEFINER (justificativa): lê contratos e status no schema private para marcar as
-- linhas; a permissão por revenda é a do extrato existente (franchise.read.all/own.read).
-- EXECUTE só para authenticated.
create function public.eva_franchise_month_statements(p_empresa_id uuid, p_period_month date default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_month date := coalesce(p_period_month, date_trunc('month', pg_catalog.now() at time zone 'America/Sao_Paulo')::date);
  u record;
  v_stmt jsonb;
  l jsonb;
  v_lines jsonb;
  v_lead uuid;
  v_excluded bigint;
  v_share bigint;
  v_units jsonb := '[]'::jsonb;
  v_total_received bigint := 0;
  v_total_share bigint := 0;
  v_total_excluded bigint := 0;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_empresa_id is null or date_trunc('month', v_month)::date <> v_month then
    raise exception 'franchise_month_statements_invalid_input' using errcode='22023';
  end if;
  for u in
    select bu.id, bu.code, bu.name from private.eva_business_units bu
     where bu.empresa_id=p_empresa_id and bu.active and bu.unit_type='franchise_external'
     order by bu.name, bu.id
  loop
    begin
      v_stmt := public.eva_revenda_share_statement(p_empresa_id, u.id, v_month);
    exception when sqlstate '42501' then
      continue;
    end;
    v_lines := '[]'::jsonb; v_excluded := 0;
    for l in select * from jsonb_array_elements(coalesce(v_stmt->'lines','[]'::jsonb)) loop
      select coalesce(c.source_lead_id, cu.source_lead_id) into v_lead
        from public.eva_finance_contracts c
        left join public.eva_finance_customers cu on cu.id=c.customer_id and cu.empresa_id=c.empresa_id
       where c.id=(l->>'contractId')::uuid and c.empresa_id=p_empresa_id;
      if v_lead is not null and coalesce(public.eva_client_status_resolve(p_empresa_id, v_lead)->>'status','')
           in ('CORTESIA','DEGUSTACAO','DEPENDENTE') then
        v_excluded := v_excluded + coalesce((l->>'shareCents')::bigint, 0);
        l := l || jsonb_build_object('excludedStatus', true, 'shareCents', 0);
      end if;
      v_lines := v_lines || jsonb_build_array(l);
    end loop;
    v_share := greatest(coalesce((v_stmt#>>'{totals,shareCents}')::bigint,0) - v_excluded, 0);
    v_total_received := v_total_received + coalesce((v_stmt#>>'{totals,receivedCents}')::bigint,0);
    v_total_share := v_total_share + v_share;
    v_total_excluded := v_total_excluded + v_excluded;
    v_units := v_units || jsonb_build_array(jsonb_build_object(
      'businessUnitId', u.id, 'code', u.code, 'name', u.name,
      'references', v_stmt->'references',
      'totals', (v_stmt->'totals') || jsonb_build_object('shareCents', v_share, 'excludedShareCents', v_excluded),
      'lines', v_lines,
      'payout', v_stmt->'payout'));
  end loop;
  return jsonb_build_object('periodMonth', v_month, 'shareBps', 3000,
    'formula', '30% x (recebido - imposto - custo LSX); plano anual desconta 12 meses de LSX',
    'units', v_units,
    'totals', jsonb_build_object('receivedCents', v_total_received, 'shareCents', v_total_share,
      'excludedShareCents', v_total_excluded, 'units', jsonb_array_length(v_units)),
    'mode', 'statement', 'externalEffects', false);
end; $$;
revoke all on function public.eva_franchise_month_statements(uuid, date) from public, anon, service_role;
grant execute on function public.eva_franchise_month_statements(uuid, date) to authenticated;

-- ── 15. Fechamento do mês ───────────────────────────────────────────────────────────────────
create table private.eva_finance_month_closes (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  period_month date not null check (date_trunc('month', period_month)::date = period_month),
  version integer not null check (version >= 1),
  snapshot jsonb not null,
  snapshot_sha256 text not null check (snapshot_sha256 ~ '^[0-9a-f]{64}$'),
  reason text not null check (char_length(btrim(reason)) between 3 and 500),
  closed_by uuid not null references auth.users(id),
  closed_at timestamptz not null default now(),
  unique (empresa_id, period_month, version)
);
alter table private.eva_finance_month_closes enable row level security;
revoke all on private.eva_finance_month_closes from public, anon, authenticated, service_role;
create policy eva_finance_month_closes_finance_read on private.eva_finance_month_closes
  for select to authenticated using ((select private.eva_n4_finance_reader(empresa_id)));

-- A fotografia do fechamento é evidência: nunca editada nem apagada (reabrir = nova versão).
create function private.eva_finance_month_close_immutable() returns trigger
language plpgsql set search_path=pg_catalog as $$
begin
  raise exception 'finance_month_close_immutable' using errcode='42501';
end; $$;
revoke all on function private.eva_finance_month_close_immutable() from public, anon, authenticated, service_role;
create trigger trg_eva_finance_month_close_immutable
  before update or delete on private.eva_finance_month_closes
  for each row execute function private.eva_finance_month_close_immutable();

-- DRE simples do mês a partir do caixa (pagamentos confirmados, data de São Paulo):
--   receita bruta − estornos − impostos (provisão de referência) = receita líquida
--   − taxas do Asaas − custo LSX (vidas dos contratos ativos × referência por vida) = margem
--   − repasse das franquias (30%) = resultado do mês.
-- Ao lado, a DRE contábil (lançamentos) para conferência e as linhas por pagamento para o
-- contador. Só ids e números de contrato: nenhum nome, CPF ou telefone.
-- SECURITY DEFINER (justificativa): lê o schema private (referências, fechamentos); autoriza
-- dentro (financeiro, c_level ou finance.dre.read). EXECUTE só para authenticated.
create function public.eva_finance_month_close_report(p_empresa_id uuid, p_period_month date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_month date := p_period_month;
  v_last date;
  v_start timestamptz;
  v_end timestamptz;
  v_lines jsonb;
  v_gross bigint; v_tax bigint; v_fee bigint; v_count integer;
  v_by_kind jsonb;
  v_reversed bigint; v_reversed_count integer;
  v_lives integer; v_company_lives integer;
  v_lsx private.eva_franchise_lsx_cost_references;
  v_lsx_cents bigint;
  v_franchise jsonb; v_share bigint;
  v_ledger jsonb;
  v_net bigint; v_margin bigint; v_result bigint;
  v_close private.eva_finance_month_closes;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if p_empresa_id is null or v_month is null or date_trunc('month', v_month)::date <> v_month then
    raise exception 'finance_month_close_invalid_input' using errcode='22023';
  end if;
  if not private.eva_n4_finance_reader(p_empresa_id) then
    raise exception 'finance_month_close_access_denied' using errcode='42501';
  end if;
  v_last := (v_month + interval '1 month' - interval '1 day')::date;
  v_start := v_month::timestamp at time zone 'America/Sao_Paulo';
  v_end := (v_month + interval '1 month')::timestamp at time zone 'America/Sao_Paulo';

  with pays as (
    select p.id, p.paid_at, (p.paid_at at time zone 'America/Sao_Paulo')::date as paid_on, p.provider,
           c.contract_number, c.id as contract_id,
           case when i.legacy_source='eva_patient_plan_annual' then 'ANUAL'
                when i.legacy_source='eva_patient_plan_upgrade' then 'UPGRADE'
                when c.billing_mode is not null and upper(c.billing_mode) like 'POST%' then 'POS_PAGO'
                else 'MENSALIDADE' end as kind,
           coalesce(r.gross_amount_cents, p.amount_cents) as gross,
           coalesce(r.provider_fee_amount_cents, 0) as fee,
           coalesce(nullif(r.tax_amount_cents, 0),
             (private.eva_finance_receivable_tax_provision_cents(p.empresa_id, coalesce(r.gross_amount_cents, p.amount_cents),
               (p.paid_at at time zone 'America/Sao_Paulo')::date)->>'cents')::bigint, 0) as tax
      from public.eva_finance_payments p
      left join public.eva_finance_installments i on i.id=p.installment_id and i.empresa_id=p.empresa_id
      left join public.eva_finance_contracts c on c.id=i.contract_id and c.empresa_id=p.empresa_id
      left join lateral (select x.* from public.eva_finance_receivables x
                          where x.payment_id=p.id and x.empresa_id=p.empresa_id
                          order by x.created_at desc limit 1) r on true
     where p.empresa_id=p_empresa_id and p.status in ('confirmed','refunded','chargeback')
       and p.paid_at >= v_start and p.paid_at < v_end
  )
  select count(*), coalesce(sum(gross),0), coalesce(sum(tax),0), coalesce(sum(fee),0),
    coalesce((select jsonb_object_agg(g.kind, jsonb_build_object('count', g.n, 'grossCents', g.cents))
      from (select kind, count(*) n, sum(gross) cents from pays group by kind) g), '{}'::jsonb),
    coalesce(jsonb_agg(jsonb_build_object('paymentId', id, 'paidOn', paid_on, 'provider', provider,
      'contractId', contract_id, 'contractNumber', contract_number, 'kind', kind,
      'grossCents', gross, 'taxCents', tax, 'feeCents', fee, 'netCents', gross - tax - fee)
      order by paid_at, id), '[]'::jsonb)
  into v_count, v_gross, v_tax, v_fee, v_by_kind, v_lines
  from pays;

  select count(*), coalesce(sum(p.amount_cents),0) into v_reversed_count, v_reversed
    from public.eva_finance_payments p
   where p.empresa_id=p_empresa_id and p.status in ('refunded','chargeback')
     and p.reversed_at >= v_start and p.reversed_at < v_end;

  -- Vidas dos contratos ativos em algum dia do mês (referência; a fatura real da LSX substitui).
  select coalesce(sum(coalesce(c.lives_count,
           case when jsonb_typeof(c.commercial_snapshot->'patientPlan'->'totalLives')='number'
                then (c.commercial_snapshot->'patientPlan'->>'totalLives')::integer end, 0)),0)::integer
    into v_lives
    from public.eva_finance_contracts c
   where c.empresa_id=p_empresa_id and c.status in ('active','completed','cancelled','suspended')
     and coalesce(c.activated_at, c.starts_at, c.created_at) < v_end
     and (c.cancelled_at is null or c.cancelled_at >= v_start);
  v_company_lives := private.eva_franchise_company_covered_lives(p_empresa_id);
  select * into v_lsx from private.eva_franchise_lsx_cost_references l
   where l.empresa_id=p_empresa_id and l.effective_from<=v_last
     and (l.effective_until is null or l.effective_until>v_last)
     and l.min_lives<=v_company_lives and (l.max_lives is null or v_company_lives<=l.max_lives)
   order by l.effective_from desc, l.created_at desc limit 1;
  v_lsx_cents := case when v_lsx.id is null then null else v_lives::bigint * v_lsx.cost_per_life_cents end;

  begin
    v_franchise := public.eva_franchise_month_statements(p_empresa_id, v_month);
  exception when others then
    v_franchise := null;
  end;
  v_share := coalesce((v_franchise#>>'{totals,shareCents}')::bigint, 0);

  begin
    v_ledger := public.eva_management_dre_scoped(p_empresa_id, v_month, v_last, null, 'corporate');
  exception when others then
    v_ledger := null;
  end;

  v_net := v_gross - v_reversed - v_tax;
  v_margin := v_net - v_fee - coalesce(v_lsx_cents, 0);
  v_result := v_margin - v_share;

  select * into v_close from private.eva_finance_month_closes
   where empresa_id=p_empresa_id and period_month=v_month order by version desc limit 1;

  return jsonb_build_object(
    'periodMonth', v_month,
    'periodEnd', v_last,
    'monthEnded', (pg_catalog.now() at time zone 'America/Sao_Paulo')::date > v_last,
    'dre', jsonb_build_object(
      'grossRevenueCents', v_gross,
      'reversalsCents', v_reversed,
      'taxCents', v_tax,
      'netRevenueCents', v_net,
      'providerFeesCents', v_fee,
      'lsxCostCents', v_lsx_cents,
      'marginCents', v_margin,
      'franchiseShareCents', v_share,
      'resultCents', v_result),
    'counts', jsonb_build_object('payments', v_count, 'reversals', v_reversed_count, 'coveredLives', v_lives),
    'byKind', v_by_kind,
    'references', jsonb_build_object(
      'lsxCostPerLifeCents', v_lsx.cost_per_life_cents, 'lsxVersion', v_lsx.version,
      'taxBasis', 'provisao_de_referencia'),
    'franchise', case when v_franchise is null then null else jsonb_build_object(
      'totals', v_franchise->'totals',
      'units', (select coalesce(jsonb_agg(jsonb_build_object('businessUnitId', x->'businessUnitId',
          'code', x->'code', 'name', x->'name', 'totals', x->'totals')), '[]'::jsonb)
        from jsonb_array_elements(v_franchise->'units') x)) end,
    'ledgerDre', v_ledger,
    'ledgerDifferenceCents', case when v_ledger is null then null
      else v_gross - coalesce((v_ledger->>'grossRevenueCents')::bigint, 0) end,
    'lines', v_lines,
    'closed', case when v_close.id is null then null else jsonb_build_object('id', v_close.id,
      'version', v_close.version, 'closedAt', v_close.closed_at, 'sha256', v_close.snapshot_sha256) end,
    'closeEnabled', private.eva_chips_flag(p_empresa_id, 'eva.finance_month_close'),
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_month_close_report(uuid, date) from public, anon, service_role;
grant execute on function public.eva_finance_month_close_report(uuid, date) to authenticated;

-- Fecha o mês: grava a fotografia do relatório com hash (nova versão a cada fechamento).
-- Só mês já encerrado, só financeiro com escrita ou c_level, só com a flag ligada.
-- SECURITY DEFINER (justificativa): grava no schema private; autoriza dentro. EXECUTE só para
-- authenticated.
create function public.eva_finance_month_close_freeze(p_empresa_id uuid, p_period_month date, p_reason text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_report jsonb;
  v_version integer;
  v_sha text;
  v_id uuid;
begin
  if auth.uid() is null then raise exception 'Sessao obrigatoria' using errcode='42501'; end if;
  if not private.eva_n4_finance_writer(p_empresa_id) then
    raise exception 'finance_month_close_access_denied' using errcode='42501';
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.finance_month_close') then
    raise exception 'finance_month_close_disabled' using errcode='55000';
  end if;
  if char_length(btrim(coalesce(p_reason,''))) not between 3 and 500 then
    raise exception 'finance_month_close_reason_required' using errcode='22023';
  end if;
  v_report := public.eva_finance_month_close_report(p_empresa_id, p_period_month);
  if not coalesce((v_report->>'monthEnded')::boolean, false) then
    raise exception 'finance_month_close_month_not_ended' using errcode='22023';
  end if;
  v_report := v_report - 'closed' - 'closeEnabled';
  v_sha := pg_catalog.encode(extensions.digest(v_report::text, 'sha256'), 'hex');
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('eva_finance_month_close:'||p_empresa_id::text||':'||p_period_month::text, 0));
  select coalesce(max(version),0)+1 into v_version from private.eva_finance_month_closes
   where empresa_id=p_empresa_id and period_month=p_period_month;
  insert into private.eva_finance_month_closes(empresa_id, period_month, version, snapshot, snapshot_sha256, reason, closed_by)
  values (p_empresa_id, p_period_month, v_version, v_report, v_sha, btrim(p_reason), auth.uid())
  returning id into v_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
  values (p_empresa_id, 'finance.month_close', v_id, 'finance.month_close.frozen',
    jsonb_build_object('periodMonth', p_period_month, 'version', v_version, 'sha256', v_sha,
      'resultCents', v_report#>'{dre,resultCents}', 'externalEffects', false), auth.uid());
  return jsonb_build_object('id', v_id, 'version', v_version, 'sha256', v_sha, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_month_close_freeze(uuid, date, text) from public, anon, service_role;
grant execute on function public.eva_finance_month_close_freeze(uuid, date, text) to authenticated;

notify pgrst, 'reload schema';
commit;
