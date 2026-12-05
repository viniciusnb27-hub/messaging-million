-- Retenção da telemetria técnica (mapa ao vivo), nasce DESLIGADA.
--
-- eva_telemetry_traces/spans/events crescem junto com cada mensagem e não
-- tinham limpeza nenhuma. A telemetria é só técnica: não é histórico comercial,
-- não é dado de cliente e o mapa ao vivo lê só o que acabou de acontecer.
--
-- * Flag global eva.ops_telemetry_retention (nasce false). Com ela desligada a
--   função não apaga nada e responde enabled=false.
-- * public.eva_ops_telemetry_retention_tick(p_limit) apaga em lote os traces
--   encerrados há mais de 30 dias (e os presos em 'running' há mais de 90);
--   spans e eventos saem junto pelo ON DELETE CASCADE já existente, e
--   agent_message_jobs.trace_id vira null (ON DELETE SET NULL, sem disparar o
--   gatilho de integridade, que só olha agent_id, device_id e status).
-- * Índices: started_at para achar o lote sem varrer a tabela, e os dois
--   índices que faltavam para o SET NULL das FKs events.span_id e
--   spans.parent_span_id não varrerem a tabela a cada span apagado.
-- * SECURITY DEFINER porque lê o flag em private (service_role não tem grant);
--   search_path vazio, confere auth.role() e EXECUTE só para service_role.
-- * O agendador só chama com EVA_OPS_TELEMETRY_RETENTION_WORKER_ENABLED=true
--   (padrão desligado), então são dois desligados.
-- dono: Diretoria/TI (liga o flag e o env do agendador depois do deploy; desligar = flag em false).

begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled)
values ('eva.ops_telemetry_retention', false)
on conflict (flag_key) do nothing;

create index if not exists eva_telemetry_traces_started_idx
  on public.eva_telemetry_traces (started_at);
create index if not exists eva_telemetry_events_span_idx
  on public.eva_telemetry_events (span_id) where span_id is not null;
create index if not exists eva_telemetry_spans_parent_idx
  on public.eva_telemetry_spans (parent_span_id) where parent_span_id is not null;

-- SECURITY DEFINER (justificativa): lê o flag em private.eva_feature_flag_defaults, sem grant para service_role; EXECUTE só para service_role (agendador).
create or replace function public.eva_ops_telemetry_retention_tick(p_limit integer default 500)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_enabled boolean;
  v_deleted integer := 0;
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'service_role_required' using errcode = '42501';
  end if;
  if p_limit is null or p_limit < 1 or p_limit > 5000 then
    raise exception 'telemetry_retention_limit_invalid' using errcode = '22023';
  end if;

  select d.enabled into v_enabled
  from private.eva_feature_flag_defaults d
  where d.flag_key = 'eva.ops_telemetry_retention';
  if not coalesce(v_enabled, false) then
    return jsonb_build_object('enabled', false, 'deletedTraces', 0);
  end if;

  with batch as (
    select t.id
    from public.eva_telemetry_traces t
    where t.started_at < now() - interval '30 days'
      and (t.state <> 'running' or t.started_at < now() - interval '90 days')
    order by t.started_at
    limit p_limit
    for update skip locked
  )
  delete from public.eva_telemetry_traces t
  using batch
  where t.id = batch.id;
  get diagnostics v_deleted = row_count;

  return jsonb_build_object('enabled', true, 'deletedTraces', v_deleted);
end;
$$;

revoke all on function public.eva_ops_telemetry_retention_tick(integer) from public, anon, authenticated;
grant execute on function public.eva_ops_telemetry_retention_tick(integer) to service_role;

comment on function public.eva_ops_telemetry_retention_tick(integer) is
  'Apaga em lote a telemetria técnica com mais de 30 dias (90 se presa em running). Só age com o flag eva.ops_telemetry_retention ligado; só service_role.';

commit;
