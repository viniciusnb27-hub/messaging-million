-- Retenção da telemetria técnica (20261026740000): flag nasce desligado, só service_role,
-- desligado não apaga nada, ligado apaga em lote só o que passou de 30 dias (90 se preso em
-- running), leva spans e eventos junto e solta o trace_id do job. Sintético, desfeito no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- ── Estrutura e grants ────────────────────────────────────────────────────────────────────
select extensions.is((select enabled from private.eva_feature_flag_defaults where flag_key='eva.ops_telemetry_retention'),
 false,'flag nasce desligado');
select extensions.ok(has_function_privilege('service_role','public.eva_ops_telemetry_retention_tick(integer)','EXECUTE'),
 'service_role executa');
select extensions.ok(not has_function_privilege(r,'public.eva_ops_telemetry_retention_tick(integer)','EXECUTE'),
 format('%s não executa',r)) from unnest(array['anon','authenticated']) r;
select extensions.has_index('public','eva_telemetry_traces','eva_telemetry_traces_started_idx','índice do lote por started_at');
select extensions.has_index('public','eva_telemetry_events','eva_telemetry_events_span_idx','índice da FK events.span_id');
select extensions.has_index('public','eva_telemetry_spans','eva_telemetry_spans_parent_idx','índice da FK spans.parent_span_id');

-- ── Fixture ───────────────────────────────────────────────────────────────────────────────
create function pg_temp.as_service() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','{"role":"service_role"}',true);
 perform set_config('request.jwt.claim.role','service_role',true);
end; $$;
create function pg_temp.as_nobody() returns void language plpgsql as $$ begin
 perform set_config('request.jwt.claims','',true);
 perform set_config('request.jwt.claim.role','',true);
end; $$;
create function pg_temp.trace(p_id uuid,p_state text,p_age interval) returns void language sql as $$
 insert into public.eva_telemetry_traces(id,state,started_at,finished_at,duration_ms,created_at)
 values(p_id,p_state,now()-p_age,case when p_state='running' then null else now()-p_age end,
  case when p_state='running' then null else 0 end,now()-p_age);
$$;

-- velho e encerrado (sai), novo (fica), running há 40 dias (fica), running há 100 dias (sai)
select pg_temp.trace('7e000000-0000-4000-8000-000000000001','ok',interval '45 days');
select pg_temp.trace('7e000000-0000-4000-8000-000000000002','ok',interval '2 days');
select pg_temp.trace('7e000000-0000-4000-8000-000000000003','running',interval '40 days');
select pg_temp.trace('7e000000-0000-4000-8000-000000000004','running',interval '100 days');
select pg_temp.trace('7e000000-0000-4000-8000-000000000005','error',interval '31 days');
insert into public.eva_telemetry_spans(id,trace_id,span_name,state,started_at) values
 ('7e100000-0000-4000-8000-000000000001','7e000000-0000-4000-8000-000000000001','teste.raiz','running',now()-interval '45 days');
insert into public.eva_telemetry_spans(id,trace_id,parent_span_id,span_name,state,started_at) values
 ('7e100000-0000-4000-8000-000000000002','7e000000-0000-4000-8000-000000000001','7e100000-0000-4000-8000-000000000001','teste.filho','running',now()-interval '45 days');
insert into public.eva_telemetry_events(trace_id,span_id,event_name,occurred_at) values
 ('7e000000-0000-4000-8000-000000000001','7e100000-0000-4000-8000-000000000002','teste.evento',now()-interval '45 days'),
 ('7e000000-0000-4000-8000-000000000002',null,'teste.evento',now()-interval '2 days');

create function pg_temp.left_traces() returns text language sql as $$
 select string_agg(right(id::text,1),',' order by id) from public.eva_telemetry_traces
 where id::text like '7e000000-%';
$$;

-- ── Só service_role ───────────────────────────────────────────────────────────────────────
select pg_temp.as_nobody();
select extensions.throws_ok($$select public.eva_ops_telemetry_retention_tick(10)$$,'42501',null,'sem service_role é negado');
select pg_temp.as_service();
select extensions.throws_ok($$select public.eva_ops_telemetry_retention_tick(0)$$,'22023',null,'limite zero é recusado');
select extensions.throws_ok($$select public.eva_ops_telemetry_retention_tick(5001)$$,'22023',null,'limite acima de 5000 é recusado');

-- ── Desligado não apaga nada ──────────────────────────────────────────────────────────────
select extensions.is(public.eva_ops_telemetry_retention_tick(500),
 jsonb_build_object('enabled',false,'deletedTraces',0),'desligado responde enabled=false');
select extensions.is(pg_temp.left_traces(),'1,2,3,4,5','desligado não apaga nenhum trace');

-- ── Ligado apaga em lote só o que venceu ──────────────────────────────────────────────────
update private.eva_feature_flag_defaults set enabled=true where flag_key='eva.ops_telemetry_retention';
select extensions.is((public.eva_ops_telemetry_retention_tick(1)->>'deletedTraces')::int,1,'lote respeita o limite');
select extensions.is(pg_temp.left_traces(),'1,2,3,5','sai primeiro o mais antigo (running há 100 dias)');
select extensions.is((public.eva_ops_telemetry_retention_tick(500)->>'deletedTraces')::int,2,'o resto vencido sai no lote seguinte');
select extensions.is(pg_temp.left_traces(),'2,3','ficam o recente e o running com menos de 90 dias');
select extensions.is((select count(*)::int from public.eva_telemetry_spans where trace_id='7e000000-0000-4000-8000-000000000001'),0,
 'spans do trace apagado saem junto');
select extensions.is((select count(*)::int from public.eva_telemetry_events where trace_id::text like '7e000000-%'),1,
 'só o evento do trace recente fica');
select extensions.is((public.eva_ops_telemetry_retention_tick(500)->>'deletedTraces')::int,0,'nada mais a apagar');

select * from extensions.finish();
rollback;
