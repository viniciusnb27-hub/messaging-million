-- Repair the canonical EVA voice flag default when an earlier migration was
-- recorded as applied without its seed row. This remains disabled by default.
begin;

insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.voice_transcription', false)
on conflict (flag_key) do update
set enabled = false;

commit;
