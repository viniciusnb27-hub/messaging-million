#!/usr/bin/env bash
# Job noturno das tags de e-mail no Cofre (ver create-email-tags.sql).
# Atualiza a lista de contabilidade e processa até EVA_EMAIL_TAGS_CIDADES cidades da fila,
# as que estão há mais tempo sem execução. Uma transação curta por cidade, com tempo limite.
# Cron sugerido: 0 3 * * * flock -n /tmp/eva-email-tags.lock <caminho>/eva-email-tags-job.sh
set -euo pipefail

CONTAINER="${EVA_COFRE_CONTAINER:-yatta-cofre-postgres-1}"
CIDADES="${EVA_EMAIL_TAGS_CIDADES:-5}"
TIMEOUT="${EVA_EMAIL_TAGS_TIMEOUT:-300s}"

psql_cofre() {
  docker exec -i "$CONTAINER" sh -c 'psql -U "${POSTGRES_USER:-postgres}" -d mega_data -v ON_ERROR_STOP=1 -At'
}

echo "$(date -Is) inicio"
printf "set statement_timeout = '%s';\nselect 'contabil ' || eva_base.atualizar_email_contabil();\n" "$TIMEOUT" | psql_cofre

fila=$(printf "select uf || ' ' || municipio from eva_base.email_tag_fila where ativo order by ultima_execucao nulls first limit %d;\n" "$CIDADES" | psql_cofre)
while read -r uf municipio; do
  [ -z "${uf:-}" ] && continue
  # Os valores vão para o SQL: só UF de 2 letras e código numérico de município.
  [[ "$uf" =~ ^[A-Z]{2}$ && "$municipio" =~ ^[0-9]{1,5}$ ]] || { echo "ignorado: $uf $municipio"; continue; }
  printf "set statement_timeout = '%s';\nselect '%s %s ' || eva_base.atualizar_email_tags('%s', '%s');\n" \
    "$TIMEOUT" "$uf" "$municipio" "$uf" "$municipio" | psql_cofre
done <<< "$fila"
echo "$(date -Is) fim"
