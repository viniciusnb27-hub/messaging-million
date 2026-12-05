begin;

-- Yatta Academy: lead release requires an Academy-approved seller by default.
--
-- Reconstructed from the production catalog (cuzhggjtfamlhdvbzafj) on 2026-10-23,
-- read-only, because the cutover SQL was applied from another machine and never
-- committed (supabase_migrations.schema_migrations has this version with empty
-- statements). Production already has this version recorded, so this file is
-- never re-applied in production; it exists only so the repository and fresh
-- databases (CI/db-local replay) match production.
--
-- Scope: default of academy.eva_lead_release_policies.require_approved
-- (false -> true) and its column comment.
--
-- Notes:
-- - academy.lead_release_allowed / lead_release_block_reason /
--   my_lead_release_status and the crm_leads gate already match production as
--   created by 20261023100200_yatta_academy_lead_release_gate.sql (that file was
--   reconstructed after this version ran), so no function is redefined here.
-- - Any data change the original SQL may have made to existing policy rows
--   cannot be recovered from the catalog and is not reproduced (no data copied).

alter table academy.eva_lead_release_policies
  alter column require_approved set default true;

comment on column academy.eva_lead_release_policies.require_approved is 'Padrao true desde 2026-10-23 (decisao do dono): so libera leads para vendedor aprovado pela Academy (academy.sellers.approved: score >= 90, nivel >= 3, 2 simulacoes aprovadas, CRM 100%, compliance safe e sem pausa; regra em src/lib/rules/scoring.ts#isSellerApproved). false = valem so o nivel minimo e a nota minima da politica.';

commit;
