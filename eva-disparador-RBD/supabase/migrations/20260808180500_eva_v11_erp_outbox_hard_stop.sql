create or replace function private.eva_block_erp_outbox_when_disabled()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
begin
  if tg_op = 'INSERT' then
    if new.status in ('pending','processing')
       and not private.eva_external_effect_allowed_internal('erp', new.empresa_id) then
      raise exception 'ERP integration is disabled; activate it manually before enqueueing commands'
        using errcode='55000';
    end if;
    return new;
  end if;

  if new.status in ('pending','processing')
     and old.status is distinct from new.status
     and not private.eva_external_effect_allowed_internal('erp', new.empresa_id) then
    raise exception 'ERP integration is disabled; activate it manually before making work executable'
      using errcode='55000';
  end if;

  return new;
end;
$$;

revoke all on function private.eva_block_erp_outbox_when_disabled() from public, anon, authenticated;

drop trigger if exists eva_block_erp_outbox_when_disabled on public.erp_integration_outbox;
create trigger eva_block_erp_outbox_when_disabled
before insert or update of status on public.erp_integration_outbox
for each row execute function private.eva_block_erp_outbox_when_disabled();
