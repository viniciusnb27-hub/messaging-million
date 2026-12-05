-- The patient portal moved from paciente.yattatecnologia.com to
-- app.mobimedical.com.br (owner, 2026-10-26). The only change in the Privacy
-- Policy and in the Terms of Use is the host they name; the wording is
-- otherwise identical. The texts live in the app
-- (src/lib/patient-privacy-policy-content.ts and
-- src/lib/patient-terms-of-use-content.ts); the registries keep only id,
-- effective date and SHA-256. Registering these versions makes them the
-- current ones, so every patient is asked to read and accept both again
-- (earlier acceptances stay as history). Forward-only: no existing row
-- changes. Release together with the portal deploy that ships the same ids.
begin;

-- Must match PATIENT_PRIVACY_POLICY in src/lib/patient-privacy-policy.ts.
insert into private.eva_patient_privacy_policy_versions(version_id, effective_at, content_sha256)
values ('portal-paciente-privacidade-v3', '2026-10-26T00:00:00-03:00',
  '023f9700e1e58ef1ed7db779faa0819a3a5a552107f98ca3e69a100a157a4dbd');

-- Must match PATIENT_TERMS_OF_USE in src/lib/patient-terms-of-use.ts.
insert into private.eva_patient_terms_versions(version_id, effective_at, content_sha256)
values ('portal-paciente-termos-v2', '2026-10-26T00:00:00-03:00',
  'a87fc0f3bd850a57aa842d8ba0ee2b1e7d319950b604aea5d7bb68e5e00b71ea');

commit;
