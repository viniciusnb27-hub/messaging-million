-- chip-pipeline, integration-connection-check and integration-readiness stop reading the private schema through PostgREST.
--
-- Production PostgREST exposes only public and graphql_public, so their
-- supabase-js `.schema("private")` reads answered 406 PGRST106: the chip
-- pipeline paired without the Salvy phone hint and the integration panels showed the Asaas,
-- Salvy, LSX webhooks and the public-data read model as unavailable. The private
-- schema stays unexposed: one public read RPC per operation, SECURITY DEFINER
-- with an empty search_path and fully qualified names, executable only by
-- service_role. Read-only; no table, flag, secret or provider changes.

begin;

-- chip-pipeline (instance_created): the Salvy number used as pairing hint.
create or replace function public.eva_chip_pipeline_inventory_phone(
  p_inventory_item_id uuid
) returns text
language sql
stable
security definer
set search_path = ''
as $$
  select item.e164
  from private.eva_salvy_inventory_items item
  where item.id = p_inventory_item_id;
$$;

-- integration-connection-check (last_events): newest receipt time of the
-- webhooks stored in private tables. Timestamps only; each source reports
-- available=false on its own when its table cannot be read.
create or replace function public.eva_integration_private_webhook_receipts(
  p_empresa_id uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_at timestamptz;
  v_result jsonb := '{}'::jsonb;
begin
  begin
    select inbox.received_at into v_at
    from private.eva_finance_asaas_event_inbox inbox
    where inbox.empresa_id = p_empresa_id
    order by inbox.received_at desc
    limit 1;
    v_result := v_result || jsonb_build_object('asaas', jsonb_build_object('at', v_at, 'available', true));
  exception when others then
    v_result := v_result || jsonb_build_object('asaas', jsonb_build_object('at', null, 'available', false));
  end;

  v_at := null;
  begin
    select inbox.received_at into v_at
    from private.eva_salvy_webhook_inbox inbox
    order by inbox.received_at desc
    limit 1;
    v_result := v_result || jsonb_build_object('salvy', jsonb_build_object('at', v_at, 'available', true));
  exception when others then
    v_result := v_result || jsonb_build_object('salvy', jsonb_build_object('at', null, 'available', false));
  end;

  v_at := null;
  begin
    select event.received_at into v_at
    from private.eva_clinic_provider_completion_webhook_events event
    order by event.received_at desc
    limit 1;
    v_result := v_result || jsonb_build_object('lsx', jsonb_build_object('at', v_at, 'available', true));
  exception when others then
    v_result := v_result || jsonb_build_object('lsx', jsonb_build_object('at', null, 'available', false));
  end;

  return v_result;
end;
$$;

-- integration-readiness: the public-data receipts and cache rows of one
-- operation (same columns, order and 1000-row limits the Edge read used).
create or replace function public.eva_public_data_runtime_rows(
  p_empresa_id uuid
) returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'provenance',
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'capability', recent.capability,
          'source_id', recent.source_id,
          'retrieved_at', recent.retrieved_at,
          'fresh_until', recent.fresh_until
        )
        order by recent.retrieved_at desc
      )
      from (
        select provenance.capability, provenance.source_id, provenance.retrieved_at, provenance.fresh_until
        from private.eva_public_data_provenance provenance
        where provenance.empresa_id = p_empresa_id
        order by provenance.retrieved_at desc
        limit 1000
      ) recent
    ), '[]'::jsonb),
    'cache',
    coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'capability', recent.capability,
          'source_id', recent.source_id,
          'updated_at', recent.updated_at,
          'fresh_until', recent.fresh_until
        )
        order by recent.updated_at desc
      )
      from (
        select cache.capability, cache.source_id, cache.updated_at, cache.fresh_until
        from private.eva_public_data_cache cache
        where cache.empresa_id = p_empresa_id
        order by cache.updated_at desc
        limit 1000
      ) recent
    ), '[]'::jsonb)
  );
$$;

revoke all on function public.eva_chip_pipeline_inventory_phone(uuid) from public, anon, authenticated;
revoke all on function public.eva_integration_private_webhook_receipts(uuid) from public, anon, authenticated;
revoke all on function public.eva_public_data_runtime_rows(uuid) from public, anon, authenticated;

grant execute on function public.eva_chip_pipeline_inventory_phone(uuid) to service_role;
grant execute on function public.eva_integration_private_webhook_receipts(uuid) to service_role;
grant execute on function public.eva_public_data_runtime_rows(uuid) to service_role;

commit;
