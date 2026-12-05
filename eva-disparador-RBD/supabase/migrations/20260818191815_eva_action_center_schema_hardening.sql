-- Align Action Center storage with its governed RPC writer before the RPC is created.
-- This is additive and preserves existing rows.

begin;

alter table public.eva_action_items
  add column if not exists created_by uuid references auth.users(id) on delete set null,
  add column if not exists updated_by uuid references auth.users(id) on delete set null;

comment on column public.eva_action_items.created_by is
  'Actor that originally created the governed action item.';
comment on column public.eva_action_items.updated_by is
  'Last actor that materially changed the governed action item.';

commit;