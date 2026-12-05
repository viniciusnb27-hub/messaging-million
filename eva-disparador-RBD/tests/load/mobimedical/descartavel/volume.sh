#!/bin/sh
# Volume 20x no Postgres descartável: 1.290.882 titulares, 1 mês de faturas.
set -u
P="docker exec -i carga-pg20x psql -X -q -U postgres -d postgres -v ON_ERROR_STOP=1"
docker exec -i carga-pg20x psql -X -q -U supabase_admin -d postgres -c "select vault.create_secret('local', 'eva_environment_marker', 'eva-carga-descartavel:local')" >/dev/null 2>&1
for f in 10_funcoes 20_volume 30_medir; do $P < ~/carga-20x/tests/load/mobimedical/sql/$f.sql || exit 1; done
T=${TITULARES:-1290882}; L=${LOTE:-99999}; M=${MESES:-1}; i=1
while [ $i -le $T ]; do
  fim=$((i + L - 1)); [ $fim -gt $T ] && fim=$T
  usado=$(docker exec carga-pg20x df -BG /var/lib/postgresql/data | awk 'NR==2{gsub("G","",$3); print $3}')
  [ "$usado" -gt 21 ] && { echo "PARADO: tmpfs com ${usado}G"; break; }
  r=$($P -tAc "select carga.gerar($i, $fim, $M)") || { echo "FALHA lote $i"; break; }
  echo "$(date +%T) $r tmpfs=${usado}G"
  i=$((fim + 1))
done
echo "sessoes..."
i=1; while [ $i -le $T ]; do fim=$((i + L - 1)); [ $fim -gt $T ] && fim=$T; $P -tAc "select carga.sessoes($i, $fim)" >/dev/null || break; i=$((fim+1)); done
$P -c "analyze" >/dev/null
$P -tAc "select pg_size_pretty(pg_database_size(current_database())), (select sum(reltuples)::bigint from pg_class c join pg_namespace n on n.oid=c.relnamespace where relkind='r' and nspname in ('public','private','auth'))"
docker exec carga-pg20x df -h /var/lib/postgresql/data | tail -1
