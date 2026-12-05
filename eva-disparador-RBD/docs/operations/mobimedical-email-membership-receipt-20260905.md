# Email campaign membership — local correction receipt

Task `MOBIMEDICAL_EMAIL_MEMBERSHIP_20260905`, base `290500ec7e26ba22b54412d45c047c10976561ce`. Capsule v2 hash `9c0905e65e507a0434ad10f46ab38d516591c792d426cdad6e9d2ba8b01c76a8`; hash is compact parsed JSON without `capsule_hash`, preserving key order. Base, authority and hash validated locally. No production or provider effects.

## Boundary and implementation

Finding `csf_aa53d956ff8c2530e1394cf7`: ownership alone allowed a removed company member to mutate campaign state or import recipients. Edge service-role writes and direct SECURITY DEFINER RPCs both required correction.

- `email-campaigns/index.ts` checks the exact owner membership in the campaign company, active=true, and denies lookup errors. Templates remain personal; no new role or global admin bypass.
- Forward migration `20260905162219_eva_email_campaign_membership_preproduction.sql` redefines start/control/resolve with active membership checks. Existing approval, consent, transition and dispatch gates remain.
- Campaign-associated delivery resolution validates the campaign regardless of category. Reports with no campaign retain their existing owner-only resolution path; this does not certify global report dispatch authorization.
- The first candidate checked membership before separate import writes. Fresh Astra review found a revocation race, so the final candidate replaces those writes with service-only `eva_import_email_campaign_recipients`. Campaign ownership, active membership, subscriptions and recipients share one transaction. It binds the campaign from RPC arguments, not recipient row metadata, and preserves existing subscriptions on conflict.
- The same review found an outbox/campaign lock inversion. Resolution now obtains the campaign lock first and revalidates outbox ownership and campaign identity after locking the outbox. Membership locks serialize concurrent revocation with the action.

Root integrated Edge/tests/manifest; Terra implemented the forward migration and isolated PostgreSQL runner; Astra independently investigated and reviewed the candidate. Review findings were confirmed in source and corrected; they were not dismissed to promote the release.

## Validation status

- Superior Business OS gate passed before implementation.
- Edge behavior and nearest email contracts: 25 tests across 2 files passed, including revoked/absent/wrong-company memberships, lookup error, non-owner, active owner, active import and failure after the preliminary Edge lookup.
- Deno check of the changed Edge Function passed.
- Manifest tests: 18 passed; the new forward migration is registered in the existing dispatch domain, with no baseline/history rewrite.
- The initial PostgreSQL candidate passed 22 scenarios before the fresh review. That is historical evidence, not certification of the subsequently corrected import/lock-order version.
- Final PostgreSQL passed 15 named scenario groups using the actual migration functions: active actions/import, service-only grants, missing role, inactive/nonowner, consent rejection, transaction rollback of both subscription and recipient, absent/wrong-company/null JWT, reports preserved without membership, and concurrent cancellation/resolution without deadlock. Authentication fixture grants only SELECT to ordinary clients; the lock interleaving is arranged as the function owner without granting client writes.
- The first fixture attempt expected the body's service-role error, but PostgreSQL correctly denied EXECUTE earlier. The test was corrected to assert both the privilege denial and missing-role body guard separately. A fixture-only direct lock setup was also corrected to use the definer owner, not broaden authenticated grants.
- Final local results demonstrate the corrected boundary in an isolated schema, not complete historical-schema compatibility. Full certification and production remain pending; the external scanner finding has not been formally closed.

## Official-input research

Notion was accessible on this pass. A targeted LSX search returned no results in the connected workspace; that does not prove the API or contract does not exist elsewhere. The following MobiMedical pages were fetched, not inferred from titles:

- [Oferta, ICP e Proposta de Valor](https://app.notion.com/p/3ad9ae5a927c81eab175fde446412c41): status `Em revisão`, version v1.1 dated 2026-07-30; contains positioning and a publication checklist, not the operational price/coverage/dependent/quota table.
- [Manual Mestre — Sistema Comercial Omnichannel MobiMedical](https://app.notion.com/p/3ad9ae5a927c81c18718f58043d52386): also `Em revisão`; identifies CRM, clinical platform, finance/contracts and Notion as distinct sources. No runtime configuration was changed based on this draft.
- [Roteamento B2C → cadastro e acesso](https://app.notion.com/p/3ad9ae5a927c811ea04aee3189c970bc): status `Mapeada`, documentation empty, no recorded last test; requires validated identity and secure temporary access but supplies no LSX session endpoint contract.

Academy search returned no results in this connected workspace. Existing legacy Academy remains the authority; do not recreate courses or treat an empty native table as proof that official material is absent. These results narrow the missing sources but do not authorize invented plans, clinical session behavior or payment activation rules.

Supabase API security/changelog guidance was checked for the implementation: [API security](https://supabase.com/docs/guides/api/securing-your-api), [changelog](https://supabase.com/changelog). No dependency, grant broadening or platform upgrade was introduced.
