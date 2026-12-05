create or replace function private.eva_block_campaign_start_when_effect_disabled()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_effect text;
begin
  if new.status::text <> 'running' then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status::text = 'running' then
    return new;
  end if;

  v_effect := case tg_table_name
    when 'blast_campaigns' then 'whatsapp'
    when 'email_campaigns' then 'email'
    else null
  end;

  if v_effect is null then
    raise exception 'Unsupported campaign table for dispatch guard' using errcode='55000';
  end if;

  if not private.eva_external_effect_allowed_internal(v_effect, new.empresa_id) then
    raise exception '% dispatch is disabled; activate it manually before starting campaigns', v_effect
      using errcode='55000';
  end if;

  return new;
end;
$$;

revoke all on function private.eva_block_campaign_start_when_effect_disabled() from public, anon, authenticated;

drop trigger if exists eva_block_blast_campaign_start on public.blast_campaigns;
create trigger eva_block_blast_campaign_start
before insert or update on public.blast_campaigns
for each row execute function private.eva_block_campaign_start_when_effect_disabled();

drop trigger if exists eva_block_email_campaign_start on public.email_campaigns;
create trigger eva_block_email_campaign_start
before insert or update on public.email_campaigns
for each row execute function private.eva_block_campaign_start_when_effect_disabled();
