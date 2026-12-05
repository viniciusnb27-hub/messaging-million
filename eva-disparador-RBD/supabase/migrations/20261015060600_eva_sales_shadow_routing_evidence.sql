begin;

alter table public.eva_orchestrator_shadow_traces
  add column if not exists covered_lives jsonb not null
    default '{"status":"missing","count":null}'::jsonb,
  add column if not exists product_mentions text[] not null default '{}',
  add column if not exists product_resolution text not null default 'registry_required',
  add column if not exists handoff_receipt_status text not null default 'not_requested';

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.eva_orchestrator_shadow_traces'::regclass
      and conname = 'eva_shadow_covered_lives_shape_check'
  ) then
    alter table public.eva_orchestrator_shadow_traces
      add constraint eva_shadow_covered_lives_shape_check
      check (jsonb_typeof(covered_lives) = 'object');
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.eva_orchestrator_shadow_traces'::regclass
      and conname = 'eva_shadow_product_mentions_check'
  ) then
    alter table public.eva_orchestrator_shadow_traces
      add constraint eva_shadow_product_mentions_check
      check (product_mentions <@ array['mobimedical', 'freemobi']::text[]);
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.eva_orchestrator_shadow_traces'::regclass
      and conname = 'eva_shadow_product_resolution_check'
  ) then
    alter table public.eva_orchestrator_shadow_traces
      add constraint eva_shadow_product_resolution_check
      check (product_resolution = 'registry_required');
  end if;

  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.eva_orchestrator_shadow_traces'::regclass
      and conname = 'eva_shadow_handoff_receipt_status_check'
  ) then
    alter table public.eva_orchestrator_shadow_traces
      add constraint eva_shadow_handoff_receipt_status_check
      check (handoff_receipt_status in ('not_requested', 'receipt_required'));
  end if;
end;
$$;

commit;
