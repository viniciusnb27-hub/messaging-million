-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610170090_pure_helpers_search_path.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente 21: fixa o search_path das funções puras criadas por 202610170014
-- (régua de cobrança) e 202610170018 (locação semanal). O linter do Supabase
-- (function_search_path_mutable) aponta funções sem search_path fixo; estas só
-- usam funções do pg_catalog, então pg_catalog basta e nada muda no resultado.
-- As migrations 0014 e 0018 não são editadas (já aplicadas).

alter function gestor_private.collection_cadence_kind(text) set search_path = pg_catalog;
alter function gestor_private.collection_installment_open(text, bigint, bigint) set search_path = pg_catalog;
alter function gestor_private.collection_format_brl(bigint) set search_path = pg_catalog;
alter function gestor_private.render_collection_template(text, jsonb) set search_path = pg_catalog;

alter function gestor_private.vehicle_rental_period_start(date, integer, integer) set search_path = pg_catalog;
alter function gestor_private.vehicle_rental_period_due_date(date, integer, integer) set search_path = pg_catalog;
alter function gestor_private.vehicle_rental_today() set search_path = pg_catalog;
alter function gestor_private.vehicle_rental_allowance_periods(integer, integer) set search_path = pg_catalog;
alter function gestor_private.vehicle_rental_fine_charge_cents(bigint, integer, bigint) set search_path = pg_catalog;

commit;

reset search_path;
