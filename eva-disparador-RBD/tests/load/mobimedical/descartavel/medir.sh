#!/bin/sh
# Copie a migration 20261023200000 para ~/carga-20x/depois.sql antes de rodar.
P="docker exec -i carga-pg20x psql -X -q -U postgres -d postgres -v ON_ERROR_STOP=1"
$P -tAc "select carga.sessoes(1, 50000)"
$P <<'SQL'
alter table public.eva_event_ledger disable trigger user;
insert into public.eva_event_ledger (empresa_id, product_id, aggregate_type, aggregate_id, event_type, reason_code, payload, causation_id)
select '8669ed16-61bf-41e1-a95a-35d27ea2972e', (select id from public.eva_products where code = 'MOBIMEDICAL'), 'finance.contract', gen_random_uuid(),
       'finance.payment.confirmed', 'FINANCE_CONTROL', '{}'::jsonb, gen_random_uuid() from generate_series(1, 500000);
alter table public.eva_event_ledger enable trigger user;
SQL
$P -c "analyze" >/dev/null
docker exec carga-pg20x df -h /var/lib/postgresql/data | tail -1
for fase in antes depois; do
  $P < ~/carga-20x/$fase.sql >/dev/null
  $P -c "analyze private.eva_finance_asaas_event_inbox; analyze public.eva_event_ledger" >/dev/null
  echo "== $fase"
  $P -tAc "select carga.medir(50000, 3)" >/dev/null
  $P -tAc "select carga.medir(50000, 20)"
  $P -tAc "select carga.medir_webhook(30)"
  $P -tAc "do \$\$ begin raise exception '%', carga.medir_compra(10, $( [ $fase = antes ] && echo 0 || echo 100 )); end \$\$" 2>&1 | grep -o '{.*}'
done
