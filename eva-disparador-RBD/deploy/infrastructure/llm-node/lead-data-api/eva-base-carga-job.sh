#!/usr/bin/env bash
# Carga inicial da Receita em eva_base.empresa (ver create-base-schema.sql), município a município.
# Processa a fila até acabar o tempo de EVA_CARGA_MINUTOS. Uma transação por município, com tempo
# limite. Município que falha sai da fila (ativo = false) para não travar os outros. Para antes de
# encher o disco, que é o mesmo da produção.
# Cron sugerido: 0 1 * * * flock -n /tmp/eva-base-carga.lock <caminho>/eva-base-carga-job.sh
set -euo pipefail

CONTAINER="${EVA_COFRE_CONTAINER:-yatta-cofre-postgres-1}"
MINUTOS="${EVA_CARGA_MINUTOS:-120}"
TIMEOUT="${EVA_CARGA_TIMEOUT:-1800s}"
DISCO_MAX="${EVA_CARGA_DISCO_MAX:-90}"

psql_cofre() {
  docker exec -i "$CONTAINER" sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d mega_data -v ON_ERROR_STOP=1 -At'
}

disco_cheio() {
  local uso
  uso=$(docker exec "$CONTAINER" df --output=pcent /var/lib/postgresql/data | tail -1 | tr -dc '0-9')
  [ "$uso" -ge "$DISCO_MAX" ]
}

echo "$(date -Is) inicio"
fim=$(( $(date +%s) + MINUTOS * 60 ))
while [ "$(date +%s)" -lt "$fim" ]; do
  if disco_cheio; then echo "parado: disco em ${DISCO_MAX}% ou mais"; break; fi
  proximo=$(echo "select uf || ' ' || municipio from eva_base.carga_receita_fila where ativo and ultima_execucao is null order by uf, municipio limit 1;" | psql_cofre)
  if [ -z "$proximo" ]; then echo "fila vazia"; break; fi
  read -r uf municipio <<< "$proximo"
  # Os valores vão para o SQL: só UF de 2 letras e código numérico de município.
  [[ "$uf" =~ ^[A-Z]{2}$ && "$municipio" =~ ^[0-9]{1,5}$ ]] || { echo "parado: valor inválido na fila: $uf $municipio"; break; }
  printf "set statement_timeout = '%s';\nselect '%s %s ' || eva_base.carregar_receita_municipio('%s', '%s');\n" \
    "$TIMEOUT" "$uf" "$municipio" "$uf" "$municipio" | psql_cofre || {
    echo "falhou: $uf $municipio"
    printf "update eva_base.carga_receita_fila set ativo = false where uf = '%s' and municipio = '%s';\n" "$uf" "$municipio" | psql_cofre
  }
done
echo "$(date -Is) fim"
