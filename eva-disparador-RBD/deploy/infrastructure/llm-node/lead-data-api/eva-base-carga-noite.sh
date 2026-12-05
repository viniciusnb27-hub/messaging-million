#!/usr/bin/env bash
# Carga noturna da base: esvazia a fila e, ao acabar uma UF, enfileira a próxima de ORDEM.
# Para no fim da janela ou quando eva-base-carga-job.sh parar por disco.
# Desligar: remover a linha do crontab. Log: ~/.local/state/eva-base-carga/cron.log
set -uo pipefail
cd "$(dirname "$0")"
ORDEM="PR SC RS SP RJ MG BA GO PE CE ES MT PA DF MS MA PB RN AM PI AL RO SE TO RR AC AP"
JANELA="${EVA_CARGA_JANELA_MINUTOS:-360}"
export EVA_CARGA_DISCO_MAX="${EVA_CARGA_DISCO_MAX:-85}"
export EVA_CARGA_TIMEOUT="${EVA_CARGA_TIMEOUT:-3600s}"
C="${EVA_COFRE_CONTAINER:-yatta-cofre-postgres-1}"
sql() { docker exec -i "$C" psql -U postgres -d mega_data -v ON_ERROR_STOP=1 -At -c "$1"; }
fim=$(( $(date +%s) + JANELA * 60 ))
while [ "$(date +%s)" -lt "$fim" ]; do
  pendentes=$(sql "select count(*) from eva_base.carga_receita_fila where ativo and ultima_execucao is null") || exit 1
  if [ "$pendentes" = "0" ]; then
    proxima=""
    for uf in $ORDEM; do
      n=$(sql "select count(*) from eva_base.carga_receita_fila where uf = '$uf'") || exit 1
      # UF já enfileirada nunca volta (DF tem 1 município). Só o piloto de PR (1 linha: Curitiba) conta como incompleto.
      if [ "$n" -eq 0 ] || { [ "$uf" = "PR" ] && [ "$n" -eq 1 ]; }; then proxima="$uf"; break; fi
    done
    if [ -z "$proxima" ]; then echo "$(date -Is) todas as UFs concluídas"; exit 0; fi
    echo "$(date -Is) enfileirando $proxima: $(sql "select eva_base.enfileirar_carga_receita('$proxima')")"
    continue
  fi
  restante=$(( (fim - $(date +%s) + 59) / 60 ))
  saida=$(EVA_CARGA_MINUTOS="$restante" ./eva-base-carga-job.sh 2>&1); rc=$?
  echo "$saida" | tail -400
  [ "$rc" = 0 ] || { echo "$(date -Is) job saiu com $rc"; exit "$rc"; }
  if echo "$saida" | grep -q '^parado:'; then exit 0; fi
done
echo "$(date -Is) fim da janela; faltam $(sql "select count(*) from eva_base.carga_receita_fila where ativo and ultima_execucao is null") municípios"
