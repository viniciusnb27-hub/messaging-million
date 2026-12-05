create schema private;
do $$ begin
  if not exists(select from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists(select from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
end $$;
create table public.devices(id uuid primary key);
create table public.conversations(id uuid primary key, device_id uuid references public.devices(id) on delete set null, contact_number text not null);
create type public.message_role as enum ('user', 'assistant', 'system');
create table public.messages(
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id),
  role public.message_role not null,
  content text,
  evolution_message_id text
);
create unique index idx_messages_evolution_id on public.messages(evolution_message_id) where evolution_message_id is not null;

insert into public.devices values
  ('00000000-0000-4000-8000-000000000001'),
  ('00000000-0000-4000-8000-000000000002');
insert into public.conversations values
  ('00000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000001','5511999990001'),
  ('00000000-0000-4000-8000-000000000012','00000000-0000-4000-8000-000000000002','5511999990002');
