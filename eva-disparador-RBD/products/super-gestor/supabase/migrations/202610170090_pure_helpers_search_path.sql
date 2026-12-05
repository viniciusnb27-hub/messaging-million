begin;

-- Frente 21: fixa o search_path das funções puras criadas por 202610170014
-- (régua de cobrança) e 202610170018 (locação semanal). O linter do Supabase
-- (function_search_path_mutable) aponta funções sem search_path fixo; estas só
-- usam funções do pg_catalog, então pg_catalog basta e nada muda no resultado.
-- As migrations 0014 e 0018 não são editadas (já aplicadas).

alter function app.collection_cadence_kind(text) set search_path = pg_catalog;
alter function app.collection_installment_open(text, bigint, bigint) set search_path = pg_catalog;
alter function app.collection_format_brl(bigint) set search_path = pg_catalog;
alter function app.render_collection_template(text, jsonb) set search_path = pg_catalog;

alter function app.vehicle_rental_period_start(date, integer, integer) set search_path = pg_catalog;
alter function app.vehicle_rental_period_due_date(date, integer, integer) set search_path = pg_catalog;
alter function app.vehicle_rental_today() set search_path = pg_catalog;
alter function app.vehicle_rental_allowance_periods(integer, integer) set search_path = pg_catalog;
alter function app.vehicle_rental_fine_charge_cents(bigint, integer, bigint) set search_path = pg_catalog;

commit;
