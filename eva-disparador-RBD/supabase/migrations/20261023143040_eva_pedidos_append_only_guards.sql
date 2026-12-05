-- MobiPedidos no banco da EVA: cópia de pedidosfreemobi supabase/migrations/20261018100200_mobipedidos_append_only_guards.sql (ceea7bf).
-- Port mecânico: public.* -> pedidos.*, internal.* -> pedidos_private.*,
-- auth.uid() -> pedidos_private.current_user_id() (perfil EVA). Nada de
-- public.* da EVA é criado ou alterado. Não aplicar em produção sem o dono.

-- WS-3 / round 1: append-only evidence and immutable published menus.
--
-- * pedidos.order_status_history and pedidos_private.audit_log: no UPDATE, DELETE or
--   TRUNCATE for anyone (including service_role and table owners).
-- * pedidos_private.outbox_events: no DELETE/TRUNCATE; UPDATE may only touch the
--   delivery columns (status, attempts, available_at, last_error,
--   delivered_at) and only from server roles (the worker runs as
--   service_role; postgres/supabase_admin for operations). Business columns
--   (type, aggregate, payload, hash, created_at...) are immutable.
-- * menu_versions: draft rows are editable; a published row can only be
--   archived (status -> archived, published_at -> null, required by the
--   baseline CHECK); archived rows are frozen. Catalog rows (categories,
--   products, modifier groups/options/links) of a non-draft version cannot be
--   updated or deleted. Inserting is still allowed (publish_menu inserts while
--   the version is draft).
--
-- Rollback: drop the triggers and functions created below.

begin;

create or replace function pedidos_private.mobipedidos_reject_mutation()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  raise exception 'MP-DATA-409-APPEND_ONLY'
    using errcode = 'P0001',
          detail = format('%s on %s.%s is not allowed', tg_op, tg_table_schema, tg_table_name);
  return null;
end;
$$;

create or replace function pedidos_private.mobipedidos_guard_outbox_update()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if row(new.id, new.tenant_id, new.restaurant_id, new.source, new.event_type,
         new.aggregate_type, new.aggregate_id, new.event_version, new.payload,
         new.payload_hash, new.created_at)
     is distinct from
     row(old.id, old.tenant_id, old.restaurant_id, old.source, old.event_type,
         old.aggregate_type, old.aggregate_id, old.event_version, old.payload,
         old.payload_hash, old.created_at) then
    raise exception 'MP-DATA-409-APPEND_ONLY'
      using errcode = 'P0001', detail = 'outbox business columns are immutable';
  end if;
  if current_user not in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'MP-DATA-403-OUTBOX_WORKER'
      using errcode = 'P0001', detail = 'only the server-side worker may update delivery state';
  end if;
  return new;
end;
$$;

drop trigger if exists order_status_history_append_only on pedidos.order_status_history;
create trigger order_status_history_append_only
  before update or delete on pedidos.order_status_history
  for each row execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists order_status_history_no_truncate on pedidos.order_status_history;
create trigger order_status_history_no_truncate
  before truncate on pedidos.order_status_history
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

drop trigger if exists audit_log_append_only on pedidos_private.audit_log;
create trigger audit_log_append_only
  before update or delete on pedidos_private.audit_log
  for each row execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists audit_log_no_truncate on pedidos_private.audit_log;
create trigger audit_log_no_truncate
  before truncate on pedidos_private.audit_log
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();

drop trigger if exists outbox_events_no_delete on pedidos_private.outbox_events;
create trigger outbox_events_no_delete
  before delete on pedidos_private.outbox_events
  for each row execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists outbox_events_no_truncate on pedidos_private.outbox_events;
create trigger outbox_events_no_truncate
  before truncate on pedidos_private.outbox_events
  for each statement execute function pedidos_private.mobipedidos_reject_mutation();
drop trigger if exists outbox_events_delivery_only on pedidos_private.outbox_events;
create trigger outbox_events_delivery_only
  before update on pedidos_private.outbox_events
  for each row execute function pedidos_private.mobipedidos_guard_outbox_update();

-- Billing meter: the positive event reference never changes, and the only
-- state move is billable -> reversed. Rows are never deleted.
create or replace function pedidos_private.mobipedidos_guard_billable_event()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'DELETE'
    or new.order_id is distinct from old.order_id
    or new.positive_event_id is distinct from old.positive_event_id
    or not (old.state = 'billable' and new.state = 'reversed') then
    raise exception 'MP-DATA-409-APPEND_ONLY'
      using errcode = 'P0001', detail = 'billable meter only moves billable -> reversed';
  end if;
  return new;
end;
$$;

drop trigger if exists order_billable_events_guard on pedidos_private.order_billable_events;
create trigger order_billable_events_guard
  before update or delete on pedidos_private.order_billable_events
  for each row execute function pedidos_private.mobipedidos_guard_billable_event();

-- ---------------------------------------------------------------------------
-- Published menu immutability.
-- ---------------------------------------------------------------------------
create or replace function pedidos_private.mobipedidos_guard_menu_version()
returns trigger
language plpgsql set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    if old.status <> 'draft' then
      raise exception 'MP-MENU-409-IMMUTABLE' using errcode = 'P0001';
    end if;
    return old;
  end if;
  if new.id is distinct from old.id
    or new.restaurant_id is distinct from old.restaurant_id
    or new.menu_id is distinct from old.menu_id
    or new.version is distinct from old.version
    or new.created_at is distinct from old.created_at then
    raise exception 'MP-MENU-409-IMMUTABLE' using errcode = 'P0001';
  end if;
  if old.status = 'draft' then
    return new;
  end if;
  if old.status = 'published' and new.status = 'archived'
    and new.snapshot is not distinct from old.snapshot
    and new.snapshot_etag is not distinct from old.snapshot_etag then
    return new;
  end if;
  raise exception 'MP-MENU-409-IMMUTABLE' using errcode = 'P0001';
end;
$$;

create or replace function pedidos_private.mobipedidos_menu_version_is_draft(p_menu_version_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select mv.status = 'draft' from pedidos.menu_versions mv where mv.id = p_menu_version_id), true);
$$;

create or replace function pedidos_private.mobipedidos_product_is_draft(p_product_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((
    select mv.status = 'draft'
    from pedidos.products p
    join pedidos.menu_versions mv on mv.id = p.menu_version_id
    where p.id = p_product_id
  ), true);
$$;

-- A modifier group is frozen once any product of a non-draft version links it.
create or replace function pedidos_private.mobipedidos_modifier_group_is_draft(p_modifier_group_id uuid)
returns boolean
language sql stable security definer set search_path = ''
as $$
  select not exists (
    select 1
    from pedidos.product_modifier_groups pmg
    join pedidos.products p on p.id = pmg.product_id
    join pedidos.menu_versions mv on mv.id = p.menu_version_id
    where pmg.modifier_group_id = p_modifier_group_id and mv.status <> 'draft'
  );
$$;

create or replace function pedidos_private.mobipedidos_guard_catalog_row()
returns trigger
language plpgsql set search_path = ''
as $$
declare
  v_editable boolean;
begin
  -- Separate statements: each one is only planned for the table that has the
  -- referenced column.
  if tg_table_name in ('categories', 'products') then
    v_editable := pedidos_private.mobipedidos_menu_version_is_draft(old.menu_version_id);
  elsif tg_table_name = 'product_modifier_groups' then
    v_editable := pedidos_private.mobipedidos_product_is_draft(old.product_id);
  elsif tg_table_name = 'modifier_groups' then
    v_editable := pedidos_private.mobipedidos_modifier_group_is_draft(old.id);
  elsif tg_table_name = 'modifier_options' then
    v_editable := pedidos_private.mobipedidos_modifier_group_is_draft(old.modifier_group_id);
  else
    v_editable := false;
  end if;
  if not v_editable then
    raise exception 'MP-MENU-409-IMMUTABLE'
      using errcode = 'P0001', detail = format('%s on %s of a published menu version', tg_op, tg_table_name);
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end;
$$;

drop trigger if exists menu_versions_immutable on pedidos.menu_versions;
create trigger menu_versions_immutable
  before update or delete on pedidos.menu_versions
  for each row execute function pedidos_private.mobipedidos_guard_menu_version();

drop trigger if exists categories_published_immutable on pedidos.categories;
create trigger categories_published_immutable
  before update or delete on pedidos.categories
  for each row execute function pedidos_private.mobipedidos_guard_catalog_row();
drop trigger if exists products_published_immutable on pedidos.products;
create trigger products_published_immutable
  before update or delete on pedidos.products
  for each row execute function pedidos_private.mobipedidos_guard_catalog_row();
drop trigger if exists product_modifier_groups_published_immutable on pedidos.product_modifier_groups;
create trigger product_modifier_groups_published_immutable
  before update or delete on pedidos.product_modifier_groups
  for each row execute function pedidos_private.mobipedidos_guard_catalog_row();
drop trigger if exists modifier_groups_published_immutable on pedidos.modifier_groups;
create trigger modifier_groups_published_immutable
  before update or delete on pedidos.modifier_groups
  for each row execute function pedidos_private.mobipedidos_guard_catalog_row();
drop trigger if exists modifier_options_published_immutable on pedidos.modifier_options;
create trigger modifier_options_published_immutable
  before update or delete on pedidos.modifier_options
  for each row execute function pedidos_private.mobipedidos_guard_catalog_row();

revoke all on function pedidos_private.mobipedidos_reject_mutation() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_guard_outbox_update() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_guard_billable_event() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_guard_menu_version() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_guard_catalog_row() from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_menu_version_is_draft(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_product_is_draft(uuid) from public, anon, authenticated, service_role;
revoke all on function pedidos_private.mobipedidos_modifier_group_is_draft(uuid) from public, anon, authenticated, service_role;

commit;
