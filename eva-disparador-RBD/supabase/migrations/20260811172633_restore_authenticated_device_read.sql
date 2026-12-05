-- The Devices page reads this table directly under RLS. Keep the underlying
-- SELECT grant for signed-in users; row access remains constrained by policy.
grant select on table public.devices to authenticated;
