-- Configuration foundation only: no provider credentials, outbound network,
-- queue worker, storage object, or public API are introduced by this migration.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values (
  'eva.voice_transcription',
  false,
  jsonb_build_object(
    'provider', 'fake',
    'max_bytes', 20971520,
    'allowed_mime_types', jsonb_build_array('audio/ogg', 'audio/opus', 'audio/mpeg', 'audio/mp4', 'audio/wav', 'audio/webm')
  )
)
on conflict (flag_key) do nothing;

commit;
