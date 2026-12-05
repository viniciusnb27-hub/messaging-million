begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Production preflight proved this table empty. Refuse an ambiguous migration
-- in any future environment rather than guessing a tenant from user_id.
alter table public.email_templates add column empresa_id uuid;
do $$
begin
  if exists (select 1 from public.email_templates where empresa_id is null) then
    raise exception 'email_templates_empresa_id_requires_explicit_migration';
  end if;
end $$;
alter table public.email_templates
  alter column empresa_id set not null,
  add constraint email_templates_empresa_id_fkey
    foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;
create index email_templates_empresa_id_idx on public.email_templates(empresa_id, created_at desc);

-- All legacy email tables are empty in the approved production preflight.
-- Fail closed instead of assigning a tenant from their historical user_id.
alter table public.email_subscriptions add column empresa_id uuid;
alter table public.email_suppressions add column empresa_id uuid;
alter table public.email_delivery_outbox add column empresa_id uuid;
do $$
begin
  if exists (select 1 from public.email_subscriptions where empresa_id is null)
     or exists (select 1 from public.email_suppressions where empresa_id is null)
     or exists (select 1 from public.email_delivery_outbox where empresa_id is null) then
    raise exception 'email_operation_scope_requires_empty_legacy_tables';
  end if;
end $$;
alter table public.email_subscriptions alter column empresa_id set not null,
  add constraint email_subscriptions_empresa_id_fkey foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;
alter table public.email_suppressions alter column empresa_id set not null,
  add constraint email_suppressions_empresa_id_fkey foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;
alter table public.email_delivery_outbox alter column empresa_id set not null,
  add constraint email_delivery_outbox_empresa_id_fkey foreign key (empresa_id) references public.crm_empresas(id) on delete cascade;
create index email_subscriptions_empresa_idx on public.email_subscriptions(empresa_id, email);
create index email_suppressions_empresa_idx on public.email_suppressions(empresa_id, email);
create index email_delivery_outbox_empresa_idx on public.email_delivery_outbox(empresa_id, campaign_id);
do $$
declare r record;
begin
  for r in select conname, conrelid::regclass as rel from pg_constraint
    where contype='u' and conrelid in ('public.email_subscriptions'::regclass,'public.email_suppressions'::regclass)
      and pg_get_constraintdef(oid) like '%user_id%'
  loop execute format('alter table %s drop constraint %I',r.rel,r.conname); end loop;
end $$;
alter table public.email_subscriptions add constraint email_subscriptions_empresa_email_topic_key unique(empresa_id,email,topic);
alter table public.email_suppressions add constraint email_suppressions_empresa_email_key unique(empresa_id,email);

create or replace function private.assert_email_outbox_empresa()
returns trigger language plpgsql security definer set search_path = pg_catalog, public as $$
declare v_empresa uuid;
declare v_recipient_campaign_id uuid;
begin
  if new.recipient_id is not null then
    if new.campaign_id is null then
      raise exception 'email_outbox_recipient_requires_campaign' using errcode='23514';
    end if;
    select campaign_id into v_recipient_campaign_id
      from public.email_campaign_recipients
     where id = new.recipient_id;
    if v_recipient_campaign_id is null or v_recipient_campaign_id is distinct from new.campaign_id then
      raise exception 'email_outbox_recipient_campaign_mismatch' using errcode='23514';
    end if;
  end if;
  if new.campaign_id is null then
    if not exists (select 1 from public.crm_empresas where id=new.empresa_id and active)
       or (coalesce(auth.jwt() ->> 'role','') <> 'service_role'
           and not (coalesce(auth.jwt() ->> 'role','') = '' and session_user in ('postgres','supabase_admin'))) then
      raise exception 'email_outbox_service_empresa_required' using errcode='42501';
    end if;
    return new;
  end if;
  select empresa_id into v_empresa from public.email_campaigns where id = new.campaign_id;
  if v_empresa is null or new.empresa_id is distinct from v_empresa then
    raise exception 'email_outbox_empresa_mismatch' using errcode='23514';
  end if;
  return new;
end $$;
drop trigger if exists assert_email_outbox_empresa on public.email_delivery_outbox;
create trigger assert_email_outbox_empresa before insert or update of campaign_id, empresa_id, recipient_id on public.email_delivery_outbox for each row execute function private.assert_email_outbox_empresa();

drop policy if exists eva_email_subscriptions_empresa_active on public.email_subscriptions;
create policy eva_email_subscriptions_empresa_active on public.email_subscriptions as restrictive for all to authenticated using (private.crm_has_empresa_access(empresa_id)) with check (private.crm_has_empresa_access(empresa_id));
drop policy if exists eva_email_suppressions_empresa_active on public.email_suppressions;
create policy eva_email_suppressions_empresa_active on public.email_suppressions as restrictive for all to authenticated using (private.crm_has_empresa_access(empresa_id)) with check (private.crm_has_empresa_access(empresa_id));
drop policy if exists eva_email_outbox_empresa_active on public.email_delivery_outbox;
create policy eva_email_outbox_empresa_active on public.email_delivery_outbox as restrictive for all to authenticated using (private.crm_has_empresa_access(empresa_id)) with check (private.crm_has_empresa_access(empresa_id));

-- New overview is explicitly operation-scoped. The legacy user-only API is
-- retained for service migration compatibility but no longer browser-callable.
revoke all on function public.get_email_campaign_overview() from public, anon, authenticated;
create or replace function public.get_email_campaign_overview(p_empresa_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, public, private as $$
begin
  perform private.eva_assert_empresa_capability(p_empresa_id,'campaigns:manage');
  return jsonb_build_object(
    'templates',coalesce((select jsonb_agg(to_jsonb(t) order by t.updated_at desc) from (select * from public.email_templates where empresa_id=p_empresa_id order by updated_at desc limit 100) t),'[]'::jsonb),
    'campaigns',coalesce((select jsonb_agg(to_jsonb(c)||jsonb_build_object('total_recipients',coalesce(s.total,0),'accepted_count',coalesce(s.accepted,0),'delivered_count',coalesce(s.delivered,0),'bounced_count',coalesce(s.bounced,0),'complained_count',coalesce(s.complained,0),'suppressed_count',coalesce(s.suppressed,0),'delivery_unknown_count',coalesce(s.delivery_unknown,0)) order by c.created_at desc) from public.email_campaigns c left join lateral (select count(*)::integer total,count(*) filter(where status in('accepted','delivered'))::integer accepted,count(*) filter(where status='delivered')::integer delivered,count(*) filter(where status='bounced')::integer bounced,count(*) filter(where status='complained')::integer complained,count(*) filter(where status='suppressed')::integer suppressed,count(*) filter(where status='delivery_unknown')::integer delivery_unknown from public.email_delivery_outbox where campaign_id=c.id and empresa_id=p_empresa_id) s on true where c.empresa_id=p_empresa_id),'[]'::jsonb),
    'subscriptions',coalesce((select jsonb_agg(to_jsonb(s) order by s.updated_at desc) from (select * from public.email_subscriptions where empresa_id=p_empresa_id order by updated_at desc limit 100) s),'[]'::jsonb),
    'suppressions',coalesce((select jsonb_agg(to_jsonb(s) order by s.created_at desc) from (select * from public.email_suppressions where empresa_id=p_empresa_id order by created_at desc limit 100) s),'[]'::jsonb)
  );
end $$;
revoke all on function public.get_email_campaign_overview(uuid) from public, anon;
grant execute on function public.get_email_campaign_overview(uuid) to authenticated, service_role;

create or replace function public.start_email_campaign(p_campaign_id uuid) returns public.email_campaigns language plpgsql security definer set search_path = '' as $$
declare campaign_row public.email_campaigns;
begin
  select * into campaign_row from public.email_campaigns where id = p_campaign_id for update;
  if campaign_row.id is null then raise exception 'email campaign not found' using errcode = 'P0002'; end if;
  perform private.eva_assert_empresa_capability(campaign_row.empresa_id,'campaigns:manage');
  if campaign_row.approval_status <> 'approved' then raise exception 'Campaign approval is required before sending' using errcode = '42501'; end if;
  if campaign_row.status in ('completed', 'cancelled') then raise exception 'email campaign cannot be restarted' using errcode = '22023'; end if;
  update public.email_campaign_recipients recipient set status = 'suppressed' where recipient.campaign_id = campaign_row.id and (exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) or (campaign_row.category = 'marketing' and (recipient.consented_at is null or recipient.consent_source is null or exists (select 1 from public.email_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.email = recipient.email) or not exists (select 1 from public.email_subscriptions subscription where subscription.empresa_id = campaign_row.empresa_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))));
  insert into public.email_delivery_outbox (user_id, empresa_id, campaign_id, recipient_id, category, recipient_email, idempotency_key, next_attempt_at)
  select campaign_row.user_id, campaign_row.empresa_id, campaign_row.id, recipient.id, campaign_row.category, recipient.email, 'email:' || campaign_row.id::text || ':' || recipient.id::text, greatest(now(), coalesce(campaign_row.scheduled_at, now())) from public.email_campaign_recipients recipient where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and not exists (select 1 from public.crm_contact_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.active and suppression.channel in ('all', 'email') and (suppression.lead_id = recipient.lead_id or exists (select 1 from public.crm_lead_identities identity_row where identity_row.empresa_id = campaign_row.empresa_id and identity_row.lead_id = suppression.lead_id and identity_row.kind = 'email' and identity_row.canonical_value = recipient.email))) and (campaign_row.category = 'transactional' or (recipient.consented_at is not null and recipient.consent_source is not null and not exists (select 1 from public.email_suppressions suppression where suppression.empresa_id = campaign_row.empresa_id and suppression.email = recipient.email) and exists (select 1 from public.email_subscriptions subscription where subscription.empresa_id = campaign_row.empresa_id and subscription.email = recipient.email and subscription.topic = campaign_row.topic and subscription.status = 'subscribed' and subscription.consented_at is not null))) on conflict (campaign_id, recipient_id) do nothing;
  with ordered as (select outbox.id, row_number() over (order by recipient.created_at, recipient.id) - 1 as position from public.email_delivery_outbox outbox join public.email_campaign_recipients recipient on recipient.id = outbox.recipient_id where outbox.campaign_id = campaign_row.id and outbox.status = 'pending') update public.email_delivery_outbox outbox set next_attempt_at = greatest(now(), coalesce(campaign_row.scheduled_at, now())) + ((ordered.position::numeric * 60) / campaign_row.rate_per_minute) * interval '1 second' from ordered where outbox.id = ordered.id;
  update public.email_campaign_recipients recipient set status = 'queued' where recipient.campaign_id = campaign_row.id and recipient.status = 'pending' and exists (select 1 from public.email_delivery_outbox outbox where outbox.recipient_id = recipient.id);
  update public.email_campaigns set status = 'running', started_at = coalesce(started_at, now()), completed_at = null, error_message = case when not exists (select 1 from public.email_delivery_outbox outbox where outbox.campaign_id = campaign_row.id and outbox.status in ('pending', 'sending')) then 'Nenhum destinatário elegível está disponível para esta campanha.' else null end where id = campaign_row.id returning * into campaign_row;
  if campaign_row.error_message is not null then update public.email_campaigns set status = 'paused' where id = campaign_row.id returning * into campaign_row; end if;
  return campaign_row;
end $$;
revoke all on function public.start_email_campaign(uuid) from public, anon;
grant execute on function public.start_email_campaign(uuid) to authenticated, service_role;

create or replace function public.control_email_campaign(p_campaign_id uuid, p_action text)
returns public.email_campaigns language plpgsql security definer set search_path = '' as $$
declare campaign_row public.email_campaigns;
begin
  if p_action not in ('pause','cancel') then raise exception 'invalid email campaign action' using errcode='22023'; end if;
  select * into campaign_row from public.email_campaigns where id=p_campaign_id for update;
  if campaign_row.id is null then raise exception 'email campaign not found' using errcode='P0002'; end if;
  perform private.eva_assert_empresa_capability(campaign_row.empresa_id,'campaigns:manage');
  if p_action='pause' then
    update public.email_campaigns set status='paused', error_message=null where id=p_campaign_id and status in ('scheduled','running') returning * into campaign_row;
  else
    update public.email_delivery_outbox set status='cancelled',next_attempt_at=null,claimed_at=null,claim_token=null,last_error='Cancelado pelo usuário' where campaign_id=p_campaign_id and status='pending';
    update public.email_campaign_recipients set status='cancelled' where campaign_id=p_campaign_id and status in ('pending','queued');
    update public.email_campaigns set status='cancelled',completed_at=now(),error_message='Campanha cancelada pelo usuário.' where id=p_campaign_id returning * into campaign_row;
  end if;
  if campaign_row.id is null then raise exception 'email campaign cannot transition from its current status' using errcode='22023'; end if;
  return campaign_row;
end $$;
revoke all on function public.control_email_campaign(uuid,text) from public,anon;
grant execute on function public.control_email_campaign(uuid,text) to authenticated,service_role;

create function public.resolve_email_delivery(p_empresa_id uuid, p_outbox_id uuid, p_resolution text)
returns public.email_delivery_outbox language plpgsql security definer set search_path = '' as $$
declare result public.email_delivery_outbox; v_campaign_empresa uuid;
begin
  if p_resolution not in ('mark_accepted','retry','cancel') then raise exception 'invalid email delivery resolution' using errcode='22023'; end if;
  select campaign.empresa_id into v_campaign_empresa from public.email_delivery_outbox outbox join public.email_campaigns campaign on campaign.id=outbox.campaign_id where outbox.id=p_outbox_id and outbox.empresa_id=p_empresa_id for update;
  if v_campaign_empresa is null or v_campaign_empresa is distinct from p_empresa_id then raise exception 'email delivery not found' using errcode='P0002'; end if;
  perform private.eva_assert_empresa_capability(p_empresa_id,'campaigns:manage');
  if p_resolution='mark_accepted' then update public.email_delivery_outbox set status='accepted',accepted_at=coalesce(accepted_at,now()),claimed_at=null,claim_token=null,next_attempt_at=null,last_error=null where id=p_outbox_id and empresa_id=p_empresa_id and status='delivery_unknown' returning * into result;
  elsif p_resolution='retry' then update public.email_delivery_outbox set status='pending',claimed_at=null,claim_token=null,next_attempt_at=now(),last_error=null where id=p_outbox_id and empresa_id=p_empresa_id and status='delivery_unknown' returning * into result;
  else update public.email_delivery_outbox set status='cancelled',claimed_at=null,claim_token=null,next_attempt_at=null,last_error='Cancelado pelo usuário' where id=p_outbox_id and empresa_id=p_empresa_id and status in ('pending','sending','delivery_unknown','failed') returning * into result; end if;
  if result.id is null then raise exception 'email delivery cannot be resolved from its current status' using errcode='22023'; end if;
  return result;
end $$;
revoke all on function public.resolve_email_delivery(uuid,text) from authenticated;
revoke all on function public.resolve_email_delivery(uuid,uuid,text) from public,anon;
grant execute on function public.resolve_email_delivery(uuid,uuid,text) to authenticated,service_role;

drop policy if exists eva_email_templates_empresa_active on public.email_templates;
create policy eva_email_templates_empresa_active on public.email_templates
  as restrictive for all to authenticated
  using (private.crm_has_empresa_access(empresa_id))
  with check (private.crm_has_empresa_access(empresa_id));

commit;
