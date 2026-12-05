-- 20261028280000_eva_conciliacao_hora_em_hora
-- Decisão do dono (28/10): a conciliação Asaas × contratos × LSX (20261027190000, flag
-- eva.finance_daily_reconciliation, desligada) passa a rodar A CADA 1 HORA, e a divergência
-- aparece como alerta na Eva da Diretoria ("Precisa de atenção") e no menu Financeiro.
--
-- O que muda:
--  1. private.eva_finance_daily_reconciliations ganha last_run_at e run_count: o relatório do dia
--     é refeito a cada hora (mesma linha por empresa e dia), não mais uma vez só.
--  2. public.eva_finance_daily_reconciliation_tick (mesma assinatura): roda de hora em hora o dia
--     todo; sem alerta duplicado (chave tipo + dia, com impressão digital dos ids): só abre alerta
--     NOVO, só atualiza o que MUDOU, e fecha o alerta cuja divergência sumiu ou ficou de outro dia.
--     Continua só leitura: não corrige nada, não chama Asaas, LSX nem WhatsApp. A parte Asaas lê a
--     conciliação do Asaas já gravada no banco (não chama a API do Asaas), então não gasta limite.
--  3. public.eva_finance_reconciliation_alerts(empresa): leitura dos alertas abertos para a lista
--     de divergências no Financeiro e para o selo do menu (financeiro ou C-Level).
--  4. public.eva_diretoria_atencao ganha o bloco finance_reconciliation (contagem de alertas
--     abertos); o corpo vivo é corrigido só no ponto esperado, dono/ACL/segurança inalterados.
-- Nenhuma flag nova: a que já existe liga tudo. Nada é ligado aqui.
begin;

alter table private.eva_finance_daily_reconciliations
  add column if not exists last_run_at timestamptz,
  add column if not exists run_count integer not null default 1 check (run_count >= 1);
update private.eva_finance_daily_reconciliations set last_run_at = generated_at where last_run_at is null;

-- ── 2. Tick de hora em hora ────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): grava no schema private e em eva_data_quality_issues;
-- EXECUTE só para service_role (o agendador) e o corpo recusa qualquer outro papel.
create or replace function public.eva_finance_daily_reconciliation_tick(p_limit integer default 20, p_at timestamptz default now())
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  v_today date := (p_at at time zone 'America/Sao_Paulo')::date;
  v_hour integer := extract(hour from (p_at at time zone 'America/Sao_Paulo'))::integer;
  e record;
  k record;
  q record;
  v_report jsonb;
  v_id uuid;
  v_runs integer;
  v_count integer;
  v_fp text;
  v_opened integer;
  v_changed integer;
  v_resolved integer;
  v_active text[];
  v_existing public.eva_data_quality_issues;
  v_done jsonb := '[]'::jsonb;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'Service role required' using errcode='42501';
  end if;
  if p_limit is null or p_limit not between 1 and 200 or p_at is null then
    raise exception 'finance_daily_reconciliation_invalid_input' using errcode='22023';
  end if;

  -- Uma rodada por empresa por hora (folga de 5 min para o agendador não perder a hora).
  for e in
    select ce.id from public.crm_empresas ce
     where private.eva_chips_flag(ce.id, 'eva.finance_daily_reconciliation')
       and not exists (select 1 from private.eva_finance_daily_reconciliations r
                        where r.empresa_id=ce.id and r.report_date=v_today
                          and coalesce(r.last_run_at, r.generated_at) > p_at - interval '55 minutes')
     order by ce.id
     limit p_limit
  loop
    v_report := private.eva_finance_daily_reconciliation_build(e.id, v_today, p_at);
    -- O Asaas fecha o dia anterior de manhã: antes das 6h a falta dele ainda não é divergência.
    if v_hour < 6 and v_report#>'{counts,asaas_reconciliation_not_running}' is not null then
      v_report := jsonb_set(jsonb_set(v_report, '{counts}', (v_report->'counts') - 'asaas_reconciliation_not_running'),
        '{divergences}', to_jsonb(greatest(coalesce((v_report->>'divergences')::integer,0)
          - coalesce((v_report#>>'{counts,asaas_reconciliation_not_running}')::integer,0), 0)));
    end if;

    insert into private.eva_finance_daily_reconciliations(empresa_id, report_date, summary, items, generated_at, last_run_at)
    values (e.id, v_today, v_report - 'items', v_report->'items', p_at, p_at)
    on conflict (empresa_id, report_date) do update
      set summary = excluded.summary, items = excluded.items,
          last_run_at = excluded.last_run_at, run_count = private.eva_finance_daily_reconciliations.run_count + 1
    returning id, run_count into v_id, v_runs;

    v_opened := 0; v_changed := 0; v_resolved := 0; v_active := '{}';

    for k in select c.* from private.eva_finance_daily_reconciliation_codes() c
              where coalesce((v_report#>>array['counts',c.code])::integer,0) > 0
    loop
      v_active := v_active || ('finance_recon_'||k.code);
      v_count := (v_report#>>array['counts',k.code])::integer;
      -- Impressão digital: o tipo, a quantidade e os ids envolvidos. Igual = nada a avisar de novo.
      v_fp := pg_catalog.md5(v_count::text || ':' || coalesce((
        select string_agg(concat_ws('|', it->>'paymentId', it->>'installmentId', it->>'contractId', it->>'clientId'), ',' order by
                 it->>'paymentId', it->>'installmentId', it->>'contractId', it->>'clientId')
          from jsonb_array_elements(v_report->'items') it where it->>'code'=k.code), ''));

      select * into v_existing from public.eva_data_quality_issues i
       where i.empresa_id=e.id and i.entity_type='finance.daily_reconciliation' and i.entity_id=v_id
         and i.issue_code='finance_recon_'||k.code and i.status in ('OPEN','ACKNOWLEDGED')
       order by (i.status='OPEN') desc limit 1;

      if not found then
        insert into public.eva_data_quality_issues(empresa_id, entity_type, entity_id, issue_code, severity, evidence)
        values (e.id, 'finance.daily_reconciliation', v_id, 'finance_recon_'||k.code, k.severity,
          jsonb_build_object('reportDate', v_report->>'reportDate', 'label', k.label, 'action', k.action,
            'count', v_count, 'fingerprint', v_fp, 'lastSeenAt', p_at,
            'sample', coalesce((select jsonb_agg(it) from (
                select it from jsonb_array_elements(v_report->'items') it where it->>'code'=k.code limit 20) s), '[]'::jsonb),
            'externalEffects', false))
        on conflict (empresa_id, entity_type, entity_id, issue_code, status) do nothing;
        v_opened := v_opened + 1;
      elsif v_existing.evidence->>'fingerprint' is distinct from v_fp then
        update public.eva_data_quality_issues set status='OPEN', severity=k.severity,
          evidence = v_existing.evidence || jsonb_build_object('count', v_count, 'fingerprint', v_fp, 'lastSeenAt', p_at,
            'changedAt', p_at,
            'sample', coalesce((select jsonb_agg(it) from (
                select it from jsonb_array_elements(v_report->'items') it where it->>'code'=k.code limit 20) s), '[]'::jsonb))
         where id=v_existing.id;
        v_changed := v_changed + 1;
      end if;
    end loop;

    -- Fecha o alerta aberto cuja divergência sumiu, e o de dias anteriores (o relatório de hoje
    -- reabre o que continuar valendo). Fechar o alerta não corrige nada no financeiro.
    for q in
      select i.id, i.empresa_id, i.entity_type, i.entity_id, i.issue_code, i.evidence
        from public.eva_data_quality_issues i
       where i.empresa_id=e.id and i.entity_type='finance.daily_reconciliation' and i.status='OPEN'
         and (i.entity_id is distinct from v_id or not (i.issue_code = any(v_active)))
    loop
      delete from public.eva_data_quality_issues r
       where r.empresa_id=q.empresa_id and r.entity_type=q.entity_type and r.entity_id is not distinct from q.entity_id
         and r.issue_code=q.issue_code and r.status='RESOLVED';
      update public.eva_data_quality_issues set status='RESOLVED', resolved_at=p_at,
        evidence = q.evidence || jsonb_build_object('resolvedBy', 'finance_hourly_reconciliation')
       where id=q.id;
      v_resolved := v_resolved + 1;
    end loop;

    update private.eva_finance_daily_reconciliations set alerts_opened = alerts_opened + v_opened where id=v_id;

    -- Livro de eventos só quando há novidade (primeira do dia, alerta novo, mudado ou fechado).
    if v_runs = 1 or v_opened + v_changed + v_resolved > 0 then
      insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, payload)
      values (e.id, 'finance.daily_reconciliation', v_id, 'finance.daily_reconciliation.generated',
        jsonb_build_object('reportDate', v_report->>'reportDate', 'divergences', v_report->'divergences',
          'alertsOpened', v_opened, 'alertsChanged', v_changed, 'alertsResolved', v_resolved,
          'run', v_runs, 'externalEffects', false));
    end if;
    v_done := v_done || jsonb_build_array(jsonb_build_object('empresaId', e.id, 'reportId', v_id,
      'run', v_runs, 'divergences', v_report->'divergences',
      'alertsOpened', v_opened, 'alertsChanged', v_changed, 'alertsResolved', v_resolved));
  end loop;

  return jsonb_build_object('processed', v_done, 'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_daily_reconciliation_tick(integer, timestamptz) from public, anon, authenticated;
grant execute on function public.eva_finance_daily_reconciliation_tick(integer, timestamptz) to service_role;

-- ── 3. Alertas abertos para a lista de divergências e o selo do menu ───────────────────────
-- SECURITY DEFINER (justificativa): lê eva_data_quality_issues e o schema private; autoriza
-- dentro (financeiro ou c_level da empresa; service_role não entra). Só ids e contagens: nenhum
-- nome, CPF ou telefone. EXECUTE só para authenticated.
create function public.eva_finance_reconciliation_alerts(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_open integer;
  v_blocking integer;
  v_last timestamptz;
  v_alerts jsonb;
begin
  if auth.uid() is null or p_empresa_id is null
     or not private.eva_n4_finance_reader(p_empresa_id) then
    raise exception 'finance_reconciliation_alerts_forbidden' using errcode='42501';
  end if;

  select max(coalesce(r.last_run_at, r.generated_at)) into v_last
    from private.eva_finance_daily_reconciliations r where r.empresa_id=p_empresa_id;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', i.id, 'code', substr(i.issue_code, length('finance_recon_')+1), 'severity', i.severity,
      'label', i.evidence->>'label', 'action', i.evidence->>'action',
      'count', coalesce((i.evidence->>'count')::integer, 0), 'reportDate', i.evidence->>'reportDate',
      'detectedAt', i.detected_at, 'changedAt', i.evidence->>'changedAt', 'sample', coalesce(i.evidence->'sample', '[]'::jsonb))
    order by case i.severity when 'BLOCKING' then 0 when 'ERROR' then 1 when 'WARNING' then 2 else 3 end,
             i.detected_at desc, i.id), '[]'::jsonb),
    count(*), count(*) filter (where i.severity='BLOCKING')
    into v_alerts, v_open, v_blocking
    from public.eva_data_quality_issues i
   where i.empresa_id=p_empresa_id and i.entity_type='finance.daily_reconciliation' and i.status='OPEN';

  return jsonb_build_object(
    'enabled', private.eva_chips_flag(p_empresa_id, 'eva.finance_daily_reconciliation'),
    'lastRunAt', v_last, 'open', v_open, 'blocking', v_blocking, 'alerts', v_alerts,
    'externalEffects', false);
end; $$;
revoke all on function public.eva_finance_reconciliation_alerts(uuid) from public, anon, service_role;
grant execute on function public.eva_finance_reconciliation_alerts(uuid) to authenticated;
comment on function public.eva_finance_reconciliation_alerts(uuid) is
  'Alertas abertos da conciliação de hora em hora (só ids e contagens) para o Financeiro e o selo do menu. SECURITY DEFINER: lê o schema private; exige financeiro ou c_level da empresa.';

-- ── 4. Diretoria: alertas da conciliação em "Precisa de atenção" ───────────────────────────
-- Mesmo método da 20261027200000: troca o texto esperado (que tem de aparecer 1 vez) no corpo
-- vivo e confere que dono, ACL, segurança e volatilidade não mudaram.
create function private.eva_conciliacao_hora_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'conciliacao_hora_patch_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'conciliacao_hora_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_conciliacao_hora_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_conciliacao_hora_patch('public.eva_diretoria_atencao(uuid)',
 $old$'data_quality_open', v_quality$old$,
 $new$'data_quality_open', v_quality,
    'finance_reconciliation', (
      select jsonb_build_object(
        'open', count(*),
        'blocking', count(*) filter (where i.severity = 'BLOCKING'),
        'errors', count(*) filter (where i.severity = 'ERROR'))
      from public.eva_data_quality_issues i
      where i.empresa_id = p_empresa_id and i.entity_type = 'finance.daily_reconciliation' and i.status = 'OPEN')$new$);

drop function private.eva_conciliacao_hora_patch(regprocedure,text,text);

commit;
