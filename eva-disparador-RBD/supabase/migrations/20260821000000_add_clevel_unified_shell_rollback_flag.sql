-- Rollback control for the C-Level unified shell.
-- Intentionally disabled by default; no tenant override or global enable is created here.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.clevel_unified_shell', false)
on conflict (flag_key) do nothing;
