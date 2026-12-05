-- Aquecimento de chips proprios sem orcamento Salvy.
--
-- The chip budget (private.eva_chip_provisioning_budgets.enabled = kill switch)
-- only makes sense for chips Salvy sold us. The owner's own chips (Chip02,
-- Chip04, Chip005...) have no Salvy request, so they may enter Automind with
-- only the server flag AUTOMIND_WARMUP_ENABLED (Edge Function gate).
-- Unchanged: active C-Level owner, chip assigned to the company, chip out of the
-- sales rotation, UAZAPI only, idempotent begin (none/removed/error -> enrolling).
--
--   * private.eva_chip_is_salvy(device): true when a Salvy pipeline run, number
--     allocation or linked Salvy number points at the device.
--   * eva_automind_enroll_begin: budget required only for Salvy chips.
--   * eva_automind_due_removals: budget off removes only Salvy chips.
--   * eva_warmup_overview: each pool member and candidate carries salvyChip.
--
-- External effects: none here; Automind is reached only by the Edge Function.

begin;

create or replace function private.eva_chip_is_salvy(p_device_id uuid)
returns boolean
language sql
stable
set search_path = pg_catalog, public, private
as $$
  select exists (select 1 from private.eva_chip_pipeline_runs r where r.device_id = p_device_id)
      or exists (select 1 from private.eva_salvy_number_allocations a
                  where a.device_id = p_device_id and a.allocation_status in ('reserved', 'active'))
      or exists (select 1 from public.salvy_numbers n where n.linked_device_id = p_device_id);
$$;
revoke all on function private.eva_chip_is_salvy(uuid) from public, anon, authenticated;

create function private.eva_aquec_patch(p_target regprocedure, p_old text, p_new text)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> 1 then
    raise exception 'aquec_patch_mismatch: %', p_target;
  end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'aquec_patch_security_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_aquec_patch(regprocedure, text, text) from public, anon, authenticated, service_role;

-- Each patch changes one exact occurrence of the live text, so the earlier
-- directorate patch of 20261026800100 (ownerCanManage, require_owner) is kept.
do $$
begin
  perform private.eva_aquec_patch(
    'public.eva_automind_enroll_begin(uuid,uuid,uuid)'::regprocedure,
    $old$if not private.eva_warmup_enabled(p_empresa_id) then$old$,
    $new$if private.eva_chip_is_salvy(p_device_id) and not private.eva_warmup_enabled(p_empresa_id) then$new$
  );
  perform private.eva_aquec_patch(
    'public.eva_automind_due_removals(integer)'::regprocedure,
    $old$when not private.eva_warmup_enabled(e.empresa_id) then 'kill_switch'$old$,
    $new$when private.eva_chip_is_salvy(e.device_id) and not private.eva_warmup_enabled(e.empresa_id) then 'kill_switch'$new$
  );
  perform private.eva_aquec_patch(
    'public.eva_warmup_overview(uuid)'::regprocedure,
    $old$'provider', d.provider,$old$,
    $new$'provider', d.provider, 'salvyChip', private.eva_chip_is_salvy(m.device_id),$new$
  );
  perform private.eva_aquec_patch(
    'public.eva_warmup_overview(uuid)'::regprocedure,
    $old$'phoneSuffix', right(coalesce(d.phone_number, ''), 4)) order by d.name)$old$,
    $new$'phoneSuffix', right(coalesce(d.phone_number, ''), 4),
        'salvyChip', private.eva_chip_is_salvy(d.id)) order by d.name)$new$
  );
end $$;

drop function private.eva_aquec_patch(regprocedure, text, text);

notify pgrst, 'reload schema';
commit;
