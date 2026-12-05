#!/bin/sh
A="docker exec -i carga-pg20x psql -X -q -U supabase_admin -d postgres"
$A -c "alter table vault.secrets disable trigger all; update vault.secrets set description='eva-homolog:local-ci' where name='eva_environment_marker'; alter table vault.secrets enable trigger all;"
{ echo "select set_config('eva_homolog.target_ref', 'local-ci', false); select set_config('eva_homolog.seed_password', 'Senha-Teste-Local-123', false);"
  cat ~/carga-20x/scripts/homolog/sql/00_trava_e_ajudantes.sql ~/carga-20x/scripts/homolog/sql/10_empresas_e_equipe.sql ~/carga-20x/scripts/homolog/sql/20_crm_e_whatsapp.sql ~/carga-20x/scripts/homolog/sql/30_mobimedical.sql; } \
  | docker exec -i carga-pg20x psql -X -q -U postgres -d postgres -v ON_ERROR_STOP=1 --single-transaction 2>&1 | grep -v NOTICE | tail -5
$A -c "alter table vault.secrets disable trigger all; update vault.secrets set description='eva-carga-descartavel:local' where name='eva_environment_marker'; alter table vault.secrets enable trigger all;"
docker exec carga-pg20x psql -U postgres -tAc "select count(*) from public.eva_finance_offers; select count(*) from private.eva_patient_plan_offer_terms"
