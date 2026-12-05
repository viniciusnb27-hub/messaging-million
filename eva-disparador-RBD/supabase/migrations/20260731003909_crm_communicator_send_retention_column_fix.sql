begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

create or replace function public.crm_communication_send_message(p_thread_id uuid,p_body text)
returns table (message_id uuid,sender_id uuid,sender_first_name text,sender_role_label text,body text,created_at timestamptz,expires_at timestamptz)
language plpgsql security definer
set search_path = pg_catalog, public, private
as $$
declare inserted public.crm_communication_messages;
begin
  if not exists (select 1 from public.crm_communication_participants participant where participant.thread_id=p_thread_id and participant.user_id=(select auth.uid())) then raise exception 'conversa nao autorizada'; end if;
  if char_length(btrim(coalesce(p_body,'')))<1 or char_length(p_body)>4000 then raise exception 'mensagem invalida'; end if;
  delete from public.crm_communication_messages message where message.expires_at<=now();
  insert into public.crm_communication_messages(thread_id,sender_id,body,expires_at)
  values(p_thread_id,(select auth.uid()),btrim(p_body),now()+interval '2 years') returning * into inserted;
  update public.crm_communication_threads set last_message_at=inserted.created_at where id=p_thread_id;
  return query
    select inserted.id,inserted.sender_id,
      split_part(trim(coalesce(nullif(profile.name,''),nullif(profile.email,''),'Colaborador')), ' ', 1),
      private.crm_communication_role_label(inserted.sender_id),inserted.body,inserted.created_at,inserted.expires_at
    from public.profiles profile where profile.id=inserted.sender_id;
end;
$$;

commit;
