-- Keep one active CRM pipeline per product in the centralized EVA operation.
-- This is deliberately forward-only: the empty MobiMedical legacy pipeline is
-- retained as a tombstone rather than deleted, preserving its stages/history.
begin;

alter table public.pipelines
  add column if not exists product_key text,
  add column if not exists archived_at timestamptz,
  add column if not exists merged_into_id uuid references public.pipelines(id) on delete restrict;

create unique index if not exists pipelines_one_active_product_per_empresa_idx
  on public.pipelines (empresa_id, product_key)
  where archived_at is null and product_key is not null;

do $$
declare
  v_empresa_id constant uuid := '8669ed16-61bf-41e1-a95a-35d27ea2972e';
  v_canonical_id constant uuid := '48d97eb1-78eb-443c-bd27-6cda0b39ae93';
  v_legacy_id constant uuid := '40458c2a-0493-4e48-aad1-fcde5036d23d';
  v_owner_id uuid;
  v_pipeline_id uuid;
  v_product_key text;
  v_stage_name text;
  v_stage_position integer;
begin
  perform pg_advisory_xact_lock(hashtextextended('eva:product-pipeline-consolidation:20260909', 0));

  -- This data reconciliation applies only to the stable MobiMedical tenant.
  -- A disposable schema-only database deliberately has no commercial tenant
  -- rows, so retain the structural DDL above and skip only this tenant-bound
  -- reconciliation. If the tenant exists, every canonical/legacy integrity
  -- assertion below remains fail-closed.
  if not exists (
    select 1
    from public.crm_empresas
    where id = v_empresa_id
  ) then
    raise notice 'Skipping MobiMedical pipeline consolidation: stable tenant is not present in this database.';
    return;
  end if;

  select owner_id into v_owner_id
  from public.pipelines
  where id = v_canonical_id
    and empresa_id = v_empresa_id
    and name = 'Comercial MobiMedical'
  for update;
  if not found then
    raise exception 'Canonical MobiMedical pipeline is not the expected pipeline';
  end if;

  perform 1
  from public.pipelines
  where id = v_legacy_id
    and empresa_id = v_empresa_id
    and name = 'Mobimedical'
  for update;
  if not found then
    raise exception 'Legacy MobiMedical pipeline is not the expected pipeline';
  end if;

  if exists (select 1 from public.crm_leads where pipeline_id = v_legacy_id)
    or exists (select 1 from public.agents where crm_pipeline_id = v_legacy_id)
    or exists (select 1 from public.pipeline_sellers where pipeline_id = v_legacy_id) then
    raise exception 'Legacy MobiMedical pipeline is not empty; explicit lead/stage mapping is required';
  end if;

  update public.pipelines
  set product_key = 'MOBIMEDICAL',
      archived_at = null,
      merged_into_id = null
  where id = v_canonical_id;

  update public.pipelines
  set product_key = 'MOBIMEDICAL',
      archived_at = coalesce(archived_at, now()),
      merged_into_id = v_canonical_id
  where id = v_legacy_id;

  -- Preserve the existing ERP & Clínica pipeline as its own product context.
  update public.pipelines
  set product_key = coalesce(product_key, 'ERP_CLINIC')
  where id = '0533b9d8-fefc-45ba-8433-62a17e0f45df'::uuid
    and empresa_id = v_empresa_id
    and archived_at is null;

  foreach v_product_key in array array['FREEMOBI', 'PRECIFICAKM']
  loop
    select id into v_pipeline_id
    from public.pipelines
    where empresa_id = v_empresa_id
      and product_key = v_product_key
      and archived_at is null;

    if v_pipeline_id is null then
      insert into public.pipelines(name, owner_id, position, empresa_id, product_key)
      values (
        case v_product_key when 'FREEMOBI' then 'Freemobi' else 'PrecificaKM' end,
        v_owner_id,
        coalesce((select max(position) + 1 from public.pipelines where empresa_id = v_empresa_id), 0),
        v_empresa_id,
        v_product_key
      )
      returning id into v_pipeline_id;
    end if;

    foreach v_stage_name in array array['Novo', 'Qualificação', 'Proposta', 'Fechado']
    loop
      v_stage_position := array_position(array['Novo', 'Qualificação', 'Proposta', 'Fechado'], v_stage_name) - 1;
      insert into public.pipeline_stages(pipeline_id, empresa_id, name, position, color)
      select v_pipeline_id, v_empresa_id, v_stage_name, v_stage_position,
        case v_stage_position when 0 then 'slate' when 1 then 'blue' when 2 then 'amber' else 'mint' end
      where not exists (
        select 1 from public.pipeline_stages
        where pipeline_id = v_pipeline_id and name = v_stage_name
      );
    end loop;
  end loop;
end;
$$;

commit;
