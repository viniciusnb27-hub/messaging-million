-- Applied in production at 20260811162905; keep this identifier aligned with the
-- Supabase migration history to prevent release-time schema drift.
-- Provider acceptance is not delivery. Preserve the existing sent_at audit
-- timestamp while recording the confirmed lifecycle reported by UAZAPI.
alter table public.message_delivery_outbox
  add column if not exists accepted_at timestamptz,
  add column if not exists delivered_at timestamptz,
  add column if not exists read_at timestamptz;

alter table public.message_delivery_outbox
  drop constraint if exists message_delivery_outbox_status_check;

alter table public.message_delivery_outbox
  add constraint message_delivery_outbox_status_check check (
    status in ('pending', 'sending', 'accepted', 'delivered', 'read', 'sent', 'delivery_unknown', 'failed', 'cancelled')
  );

-- Historical `sent` meant provider acceptance. Keep those rows available and
-- make their meaning explicit without rewriting their audit history.
update public.message_delivery_outbox
set status = 'accepted',
    accepted_at = coalesce(accepted_at, sent_at, updated_at, created_at)
where status = 'sent';

create index if not exists idx_message_delivery_outbox_provider_receipt
  on public.message_delivery_outbox (device_id, provider_message_id)
  where provider_message_id is not null;
