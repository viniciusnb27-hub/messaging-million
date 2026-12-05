-- Integrações -> MobiMedical / LSX como fornecedor (/integracoes?i=lsx): uma tela para a
-- Diretoria ver e cuidar de tudo que é da LSX (conexão, custo, vidas, rotinas e falhas).
--
-- O que esta migration cria (só leitura agregada e uma chave por rotina; nenhuma tabela nova):
-- 1. private.eva_lsx_supplier_flag_catalog(): quais chaves (feature flags) a tela liga e desliga.
-- 2. public.eva_lsx_supplier_status(p_empresa_id): estado das rotinas (chave, última execução,
--    falhas abertas), vidas na Eva x LSX por status, custo por vida e custo mensal estimado,
--    divergências da conciliação diária e as últimas falhas (só código e hora, sem dado pessoal).
-- 3. public.eva_lsx_supplier_set_flag(...): liga/desliga UMA chave do catálogo (Diretoria, com
--    motivo; grava eva_feature_flag_audit e eva_event_ledger e preserva o config da chave).
--
-- Reaproveita: eva_client_status_resolve (status único), eva_franchise_lsx_cost_references
-- (referência por vida), eva_finance_daily_reconciliations (conciliação N4) e as filas da LSX.
-- Nenhuma chave nova, nenhuma chave ligada, nenhuma chamada à LSX.
-- dono: Diretoria (Ederson) liga e desliga as rotinas da LSX pela tela, com motivo.
--
-- SECURITY DEFINER (justificativa): as filas da LSX, a referência de custo e as chaves ficam no
-- schema private, fora do alcance do navegador. A leitura confere por dentro gestor da empresa
-- e devolve só contagens, datas e códigos fixos (nunca CPF, nome, telefone, e-mail ou id de
-- paciente). A escrita exige a Diretoria (mesma regra do Meta Ads e dos Anúncios) e só aceita
-- chaves do catálogo. GRANT restrito a authenticated; revoke de public e anon.
begin;

insert into public.eva_reason_codes(code, domain, title, risk_class)
values ('LSX_SUPPLIER_CONTROL', 'INTEGRATIONS',
        'LSX como fornecedor: chave de rotina ligada ou desligada pela Diretoria', 'HIGH')
on conflict (code) do nothing;

-- Chaves que a tela liga e desliga (uma por rotina).
create function private.eva_lsx_supplier_flag_catalog()
returns table (routine text, flag_key text, sort_order integer)
language sql immutable set search_path = '' as $$
  values
    ('status_autoapply', 'eva.lsx_status_autoapply', 1),
    ('profile_mirror', 'eva.clinic_lsx_phone_mirror', 2),
    ('patient_import', 'eva.clinic_lsx_import', 3),
    ('profile_import', 'eva.clinic_lsx_profile_import', 4),
    ('courtesy_sync', 'eva.clinic_courtesy', 5),
    ('trial_sync', 'eva.clinic_trial', 6),
    ('daily_reconciliation', 'eva.finance_daily_reconciliation', 7)
$$;
revoke all on function private.eva_lsx_supplier_flag_catalog() from public, anon, authenticated, service_role;

create function public.eva_lsx_supplier_status(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer
set search_path = pg_catalog, public, private
set statement_timeout = '20s' as $$
declare
  v_diretoria boolean;
  v_today date := (pg_catalog.now() at time zone 'America/Sao_Paulo')::date;
  v_routines jsonb;
  v_lives jsonb;
  v_cost jsonb;
  v_failures jsonb;
  v_recon jsonb;
  v_covered integer;
  v_ref private.eva_franchise_lsx_cost_references;
  v_sync_last timestamptz;
  v_truncated boolean;
begin
  if p_empresa_id is null or not coalesce(private.crm_can_manage_empresa(p_empresa_id), false) then
    raise exception 'lsx_supplier_forbidden' using errcode = '42501';
  end if;
  v_diretoria := coalesce(private.eva_meta_ads_is_diretoria(p_empresa_id, auth.uid()), false);

  -- Rotinas: chave, última execução e falhas abertas de cada uma.
  select coalesce(jsonb_agg(jsonb_build_object(
           'key', f.routine,
           'flagKey', f.flag_key,
           'enabled', coalesce(o.enabled, d.enabled, false),
           'flagUpdatedAt', o.updated_at,
           'lastRunAt', case f.routine
             when 'status_autoapply' then (select max(s.updated_at) from private.eva_clinic_financial_syncs s
                                            where s.empresa_id = p_empresa_id and s.status in ('VERIFIED', 'SUPERSEDED'))
             when 'profile_mirror' then (select max(j.finished_at) from private.eva_clinic_lsx_profile_mirror_jobs j
                                          where j.empresa_id = p_empresa_id and j.status = 'SUCCEEDED')
             when 'patient_import' then (select max(r.finished_at) from private.eva_clinic_lsx_import_runs r
                                          where r.empresa_id = p_empresa_id and r.status = 'COMPLETED')
             when 'profile_import' then (select max(r.finished_at) from private.eva_clinic_lsx_import_runs r
                                          where r.empresa_id = p_empresa_id and r.status = 'COMPLETED')
             when 'courtesy_sync' then (select max(j.updated_at) from private.eva_clinic_courtesy_lsx_jobs j
                                         where j.empresa_id = p_empresa_id and j.status = 'VERIFIED')
             when 'daily_reconciliation' then (select max(x.generated_at) from private.eva_finance_daily_reconciliations x
                                                where x.empresa_id = p_empresa_id)
             else null end,
           'openFailures', case f.routine
             when 'status_autoapply' then (select count(*) from private.eva_clinic_financial_syncs s
                                            where s.empresa_id = p_empresa_id and s.status = 'UNKNOWN')
             when 'profile_mirror' then (select count(*) from private.eva_clinic_lsx_profile_mirror_jobs j
                                          where j.empresa_id = p_empresa_id and j.status = 'FAILED'
                                            and j.finished_at > pg_catalog.now() - interval '7 days')
             when 'patient_import' then (select count(*) from private.eva_clinic_lsx_import_runs r
                                          where r.empresa_id = p_empresa_id and r.status = 'FAILED'
                                            and r.finished_at > pg_catalog.now() - interval '7 days')
             when 'courtesy_sync' then (select count(*) from private.eva_clinic_courtesy_lsx_jobs j
                                         where j.empresa_id = p_empresa_id and j.status in ('FAILED', 'REVIEW'))
             else 0 end,
           'pending', case f.routine
             when 'profile_mirror' then (select count(*) from private.eva_clinic_lsx_profile_mirror_jobs j
                                          where j.empresa_id = p_empresa_id and j.status in ('PENDING', 'RUNNING'))
             when 'courtesy_sync' then (select count(*) from private.eva_clinic_courtesy_lsx_jobs j
                                         where j.empresa_id = p_empresa_id and j.status in ('READY', 'CLAIMED'))
             when 'status_autoapply' then (select count(*) from private.eva_clinic_financial_syncs s
                                            where s.empresa_id = p_empresa_id and s.status in ('READY', 'CLAIMED'))
             else 0 end
         ) order by f.sort_order), '[]'::jsonb)
    into v_routines
    from private.eva_lsx_supplier_flag_catalog() f
    join private.eva_feature_flag_defaults d on d.flag_key = f.flag_key
    left join private.eva_feature_flag_overrides o
      on o.flag_key = f.flag_key and o.empresa_id = p_empresa_id;

  -- Última sincronização: a última confirmação de ativar/inativar na LSX.
  select max(s.updated_at) into v_sync_last from private.eva_clinic_financial_syncs s
   where s.empresa_id = p_empresa_id and s.status in ('VERIFIED', 'SUPERSEDED');

  -- Vidas: quem tem vínculo ativo com a LSX, status único da Eva x o que a LSX tem hoje
  -- (última confirmação da Eva; sem ela, o que a importação leu da LSX). Até 5 mil vínculos.
  with bound as materialized (
    select b.client_id from public.eva_clinic_provider_bindings b
     where b.empresa_id = p_empresa_id and b.provider_key = 'MOBIMEDICAL' and b.status = 'ACTIVE'
     limit 5001
  ), capped as materialized (
    select client_id from bound limit 5000
  ), st as materialized (
    select c.client_id,
           coalesce(public.eva_client_status_resolve(p_empresa_id, c.client_id)->>'status', 'SEM_STATUS') as status
      from capped c
  ), last_sync as materialized (
    select distinct on (s.client_id) s.client_id, s.financial_state->>'financialStatus' as fin
      from private.eva_clinic_financial_syncs s
     where s.empresa_id = p_empresa_id and s.status in ('VERIFIED', 'SUPERSEDED')
     order by s.client_id, s.updated_at desc
  ), imp as materialized (
    select distinct on (ip.client_id) ip.client_id, ip.provider_status
      from private.eva_clinic_lsx_import_patients ip
     where ip.empresa_id = p_empresa_id and ip.client_id is not null
     order by ip.client_id, ip.last_seen_at desc
  ), joined as materialized (
    select st.status,
           coalesce(m.lsx_active, false) as eva_active,
           case when ls.fin = 'PAGANTE' then 'active'
                when ls.fin in ('ATRASADO', 'CANCELADO') then 'inactive'
                when imp.provider_status = 'ACTIVE' then 'active'
                when imp.provider_status = 'INACTIVE' then 'inactive'
                else 'unknown' end as lsx_state
      from st
      left join private.eva_client_status_lsx_map m on m.status = st.status
      left join last_sync ls on ls.client_id = st.client_id
      left join imp on imp.client_id = st.client_id
  )
  select jsonb_build_object(
           'byStatus', coalesce((select jsonb_object_agg(g.status, jsonb_build_object(
                'eva', g.n, 'lsxActive', g.a, 'lsxInactive', g.i, 'lsxUnknown', g.u))
              from (select j.status, count(*) as n,
                           count(*) filter (where j.lsx_state = 'active') as a,
                           count(*) filter (where j.lsx_state = 'inactive') as i,
                           count(*) filter (where j.lsx_state = 'unknown') as u
                      from joined j group by j.status) g), '{}'::jsonb),
           'bound', (select count(*) from joined),
           'evaActive', (select count(*) from joined where eva_active),
           'lsxActive', (select count(*) from joined where lsx_state = 'active'),
           'lsxInactive', (select count(*) from joined where lsx_state = 'inactive'),
           'lsxUnknown', (select count(*) from joined where lsx_state = 'unknown'),
           'divergent', (select count(*) from joined
                          where (eva_active and lsx_state = 'inactive')
                             or (not eva_active and lsx_state = 'active'))),
         (select count(*) from bound) > 5000
    into v_lives, v_truncated;
  v_lives := v_lives || jsonb_build_object('truncated', v_truncated);

  -- Custo: referência por vida da faixa que cobre as vidas dos planos ativos (a mesma base dos 30%).
  v_covered := private.eva_franchise_company_covered_lives(p_empresa_id);
  select * into v_ref from private.eva_franchise_lsx_cost_references l
   where l.empresa_id = p_empresa_id and l.effective_from <= v_today
     and (l.effective_until is null or l.effective_until > v_today)
     and l.min_lives <= v_covered and (l.max_lives is null or v_covered <= l.max_lives)
   order by l.effective_from desc, l.created_at desc limit 1;
  v_cost := jsonb_build_object(
    'coveredLives', v_covered,
    'tier', case when v_ref.id is null then null else jsonb_build_object(
      'tierCode', v_ref.tier_code, 'minLives', v_ref.min_lives, 'maxLives', v_ref.max_lives,
      'costPerLifeCents', v_ref.cost_per_life_cents, 'effectiveFrom', v_ref.effective_from) end,
    'estimatedMonthlyCents', case when v_ref.id is null then null
                                  else v_covered::bigint * v_ref.cost_per_life_cents end);

  -- Conciliação diária: só o que diz respeito à LSX (códigos lsx_*), do último relatório.
  select jsonb_build_object(
           'reportDate', pg_catalog.to_char(x.report_date, 'YYYY-MM-DD'),
           'generatedAt', x.generated_at,
           'lsxDivergences', coalesce((select sum(e.value::integer) from jsonb_each_text(x.summary->'counts') e
                                        where e.key like 'lsx\_%'), 0))
    into v_recon
    from private.eva_finance_daily_reconciliations x
   where x.empresa_id = p_empresa_id
   order by x.report_date desc limit 1;

  -- Últimas falhas: só fonte, código fixo e hora. Nenhum id de paciente sai daqui.
  select coalesce(jsonb_agg(jsonb_build_object('source', e.source, 'code', e.code, 'at', e.at)
                            order by e.at desc), '[]'::jsonb)
    into v_failures
    from (
      select u.source, u.code, u.at from (
        select 'courtesy'::text as source, coalesce(j.last_code, 'courtesy_sync_failed') as code, j.updated_at as at
          from private.eva_clinic_courtesy_lsx_jobs j
         where j.empresa_id = p_empresa_id and j.status in ('FAILED', 'REVIEW')
        union all
        select 'mirror', coalesce(j.last_code, 'profile_mirror_failed'), coalesce(j.finished_at, j.updated_at)
          from private.eva_clinic_lsx_profile_mirror_jobs j
         where j.empresa_id = p_empresa_id and j.status = 'FAILED'
        union all
        select 'import', coalesce(r.error_code, 'import_failed'), coalesce(r.finished_at, r.updated_at)
          from private.eva_clinic_lsx_import_runs r
         where r.empresa_id = p_empresa_id and r.status = 'FAILED'
        union all
        select 'sync', 'sync_unknown', s.updated_at
          from private.eva_clinic_financial_syncs s
         where s.empresa_id = p_empresa_id and s.status = 'UNKNOWN'
      ) u order by u.at desc limit 8
    ) e;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'diretoria', v_diretoria,
    'generatedAt', pg_catalog.now(),
    'routines', v_routines,
    'lastSyncAt', v_sync_last,
    'lastImport', (select jsonb_build_object('mode', r.mode, 'status', r.status, 'finishedAt', r.finished_at,
                          'providerCount', r.provider_count, 'missingCount', r.missing_count, 'pagesRead', r.pages_read)
                     from private.eva_clinic_lsx_import_runs r
                    where r.empresa_id = p_empresa_id order by r.started_at desc limit 1),
    'lives', v_lives,
    'cost', v_cost,
    'reconciliation', v_recon,
    'failures', v_failures,
    'externalEffects', false);
end $$;
revoke all on function public.eva_lsx_supplier_status(uuid) from public, anon;
grant execute on function public.eva_lsx_supplier_status(uuid) to authenticated;

-- Liga ou desliga UMA chave do catálogo. Preserva o config (a RPC genérica o regravaria).
create function public.eva_lsx_supplier_set_flag(
  p_empresa_id uuid, p_flag_key text, p_enabled boolean, p_reason text
) returns jsonb language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare
  v_user uuid := private.eva_ads_integration_require_diretoria(p_empresa_id);
  v_reason text := private.eva_ads_integration_reason(p_reason);
  v_routine text;
  v_previous jsonb;
  v_row private.eva_feature_flag_overrides;
begin
  select f.routine into v_routine from private.eva_lsx_supplier_flag_catalog() f
   where f.flag_key = p_flag_key;
  if v_routine is null or p_enabled is null
     or not exists (select 1 from private.eva_feature_flag_defaults d where d.flag_key = p_flag_key) then
    raise exception 'lsx_supplier_unknown_flag' using errcode = '22023';
  end if;
  select to_jsonb(o) into v_previous from private.eva_feature_flag_overrides o
   where o.empresa_id = p_empresa_id and o.flag_key = p_flag_key;
  insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config, updated_by, updated_at)
  values (p_empresa_id, p_flag_key, p_enabled, '{}'::jsonb, v_user, now())
  on conflict (empresa_id, flag_key) do update
    set enabled = excluded.enabled, updated_by = excluded.updated_by, updated_at = now()
  returning * into v_row;
  insert into private.eva_feature_flag_audit(empresa_id, flag_key, previous_value, new_value,
                                             reason, actor_user_id, actor_role)
  values (p_empresa_id, p_flag_key, v_previous,
          jsonb_build_object('enabled', v_row.enabled, 'config', v_row.config),
          v_reason, v_user, coalesce(auth.role(), ''));
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type,
                                      reason_code, payload, actor_user_id)
  values (p_empresa_id, 'lsx.supplier', p_empresa_id, 'lsx.supplier.flag.changed', 'LSX_SUPPLIER_CONTROL',
          jsonb_build_object('source', 'EVA_LSX_SUPPLIER', 'routine', v_routine, 'flagKey', p_flag_key,
                             'enabled', p_enabled, 'previousEnabled', (v_previous->>'enabled')::boolean,
                             'reason', v_reason), v_user);
  return jsonb_build_object('key', p_flag_key, 'enabled', v_row.enabled, 'updatedAt', v_row.updated_at);
end $$;
revoke all on function public.eva_lsx_supplier_set_flag(uuid, text, boolean, text) from public, anon;
grant execute on function public.eva_lsx_supplier_set_flag(uuid, text, boolean, text) to authenticated;

notify pgrst, 'reload schema';
commit;
