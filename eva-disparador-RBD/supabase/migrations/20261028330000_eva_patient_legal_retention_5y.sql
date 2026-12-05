-- Owner decision (2026-10-26): relevant customer data (registration, even if
-- incomplete, phone, care history, purchases and conversations) is kept for
-- 5 years, for legal certainty and to offer other MobiMedical/Eva products and
-- services to the same customers; the data subject can object to contact
-- (SAIR), ask for access, correction and, when the law allows, anonymization.
-- Only the wording of the Privacy Policy and of the Terms of Use changes. The
-- texts live in the app (src/lib/patient-privacy-policy-content.ts and
-- src/lib/patient-terms-of-use-content.ts); the registries keep only id,
-- effective date and SHA-256. Registering these versions makes them the
-- current ones, so every patient is asked to read and accept both again
-- (earlier acceptances stay as history). Forward-only: no existing row
-- changes. Release together with the portal deploy that ships the same ids.
begin;

-- Must match PATIENT_PRIVACY_POLICY in src/lib/patient-privacy-policy.ts.
insert into private.eva_patient_privacy_policy_versions(version_id, effective_at, content_sha256)
values ('portal-paciente-privacidade-v4', '2026-10-26T00:00:00-03:00',
  '2866fc7b853357a8824059e921fca1ae24197f9332469122d1c93140869696e2');

-- Must match PATIENT_TERMS_OF_USE in src/lib/patient-terms-of-use.ts.
insert into private.eva_patient_terms_versions(version_id, effective_at, content_sha256)
values ('portal-paciente-termos-v3', '2026-10-26T00:00:00-03:00',
  '0f484338e3817b9156027f263e003811b436ef698f680552e84e661dcdf22295');

commit;
