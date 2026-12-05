-- Final patient Privacy Policy (owner, 2026-10-17): the legal draft banner is
-- removed and the open fields are filled (Encarregado/DPO, privacy contact,
-- hosting region and the named processors). The text lives in the app
-- (src/lib/patient-privacy-policy-content.ts); the registry keeps only its id,
-- effective date and SHA-256. Registering v2 makes it the current version, so
-- every patient is asked to read and accept it again (v1 acceptances stay as
-- history). Forward-only: no existing row changes.
begin;

-- Must match PATIENT_PRIVACY_POLICY in src/lib/patient-privacy-policy.ts.
insert into private.eva_patient_privacy_policy_versions(version_id, effective_at, content_sha256)
values ('portal-paciente-privacidade-v2', '2026-10-17T00:00:00-03:00',
  'af3c66092ddc700d67ede90c5e7b939b9e6fc81f4cfb3ae0b47c37020c675b12');

commit;
