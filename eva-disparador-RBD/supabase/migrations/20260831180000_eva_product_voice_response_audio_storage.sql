-- Private, server-only storage for approved reusable EVA voice assets.
begin;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('eva-voice-library', 'eva-voice-library', false, 2097152, array['audio/ogg'])
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

-- There are deliberately no authenticated/browser policies. The C-Level
-- renderer uses the server service key and returns only an aggregate receipt.
revoke all on storage.objects from anon, authenticated;

commit;
