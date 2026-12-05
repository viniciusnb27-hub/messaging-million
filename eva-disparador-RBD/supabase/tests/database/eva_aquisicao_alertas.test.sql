begin;

create extension if not exists pgtap with schema extensions;

select plan(17);

select has_column('public', 'crm_lead_acquisition_touches', 'first_touch_sent_at', 'toque guarda quando a Eva falou primeiro');
select has_function('public', 'eva_acquisition_stalled_leads', array['uuid', 'timestamp with time zone', 'timestamp with time zone'], 'RPC de leads parados existe');
select ok(
  not has_function_privilege('anon', 'public.eva_acquisition_stalled_leads(uuid,timestamptz,timestamptz)', 'EXECUTE')
  and has_function_privilege('authenticated', 'public.eva_acquisition_stalled_leads(uuid,timestamptz,timestamptz)', 'EXECUTE'),
  'leads parados: só quem está logado'
);
select ok(
  (select not p.prosecdef from pg_proc p where p.oid = 'public.eva_acquisition_stalled_leads(uuid,timestamptz,timestamptz)'::regprocedure),
  'leads parados é SECURITY INVOKER (a RLS da captação decide)'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_aquisicao_alert_cycle(timestamptz)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_aquisicao_alert_cycle(timestamptz)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_aquisicao_alert_cycle(timestamptz)', 'EXECUTE'),
  'ciclo: só service_role'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.alertas_aquisicao'), false,
  'flag eva.alertas_aquisicao nasce desligada'
);
select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.resumo_diario_dono'), false,
  'flag eva.resumo_diario_dono nasce desligada'
);
select ok(
  (select count(*) from pg_trigger where tgname = 'eva_acquisition_first_touch_mark' and not tgisinternal) = 1,
  'gatilho em messages marca a primeira fala'
);
select ok(
  (select pg_get_triggerdef(t.oid) from pg_trigger t where t.tgname = 'eva_acquisition_first_touch_mark' and not t.tgisinternal)
    ilike '%WHEN%assistant%',
  'gatilho só dispara para fala da Eva (sem subtransação nas demais mensagens)'
);
select ok(
  (select p.prosrc from pg_proc p where p.oid = 'public.eva_aquisicao_alert_cycle(timestamptz)'::regprocedure)
    like '%r.status in (''ATIVO'', ''ESPERANDO'')%' and
  (select p.prosrc from pg_proc p where p.oid = 'public.eva_aquisicao_alert_cycle(timestamptz)'::regprocedure)
    like '%vendedor_desde%',
  'devolução à Eva só com Flow em andamento esperando o vendedor'
);
select ok(
  (select p.prosrc from pg_proc p where p.oid = 'public.eva_aquisicao_alert_cycle(timestamptz)'::regprocedure)
    like '%lm.role = ''user'' or c.paused_by::text = ''ai''%'
  and (select p.prosrc from pg_proc p where p.oid = 'public.eva_aquisicao_alert_cycle(timestamptz)'::regprocedure)
    not like '%c.updated_at%',
  'passagem sem resposta: fala do cliente não conta como resposta'
);
select ok(
  (select p.prosrc from pg_proc p where p.oid = 'public.eva_aquisicao_alert_cycle(timestamptz)'::regprocedure)
    like '%coalesce(t.meta_ad_id, '''')%',
  'gasto sem lead casa também pelo anúncio do toque CTWA'
);

-- Ciclo com as flags desligadas não levanta nada.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_aquisicao_alert_cycle()->>'alerts', 'false', 'flag desligada: ciclo não age');
select is((public.eva_aquisicao_alert_cycle()->>'summaryQueued')::integer, 0, 'flag desligada: sem resumo');

-- Com a flag ligada e sem dado, o ciclo roda e resolve.
reset role;
insert into private.eva_feature_flag_defaults(flag_key, enabled)
  values ('eva.alertas_aquisicao', true)
  on conflict (flag_key) do update set enabled = true;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_aquisicao_alert_cycle()->>'alerts', 'true', 'flag ligada: ciclo roda');
select ok(
  (public.eva_aquisicao_alert_cycle(timestamptz '2026-11-01 03:00:00-03')->>'lateFirstTouch') is not null,
  'fora do horário o ciclo responde sem erro'
);
reset role;

-- Captação ligada e nenhuma fonte cadastrada: o alerta de pré-requisito pega a empresa.
insert into public.crm_empresas(id, name, slug, active) values
  ('f1c10000-0000-4000-8000-000000000001', 'Alertas fixture', 'aquisicao-alertas-fixture', true);
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('f1c10000-0000-4000-8000-000000000001', 'eva.lead_capture_ads', true);
delete from private.eva_lead_intake_sources where empresa_id = 'f1c10000-0000-4000-8000-000000000001';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select ok(
  (public.eva_aquisicao_alert_cycle()->>'prerequisitesMissing')::integer >= 1,
  'flag de captação ligada e zero fontes: alerta de pré-requisito'
);
reset role;

select * from finish();

rollback;
