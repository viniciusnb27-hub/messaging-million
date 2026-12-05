#!/bin/sh
# Carga no Supabase da homologação a partir da VPS (k6 em container, CPU limitada).
#   ANON_KEY=... SENHA=... RODADAS="1x 20x" sh rodar-supabase.sh
#   SCRIPT=supabase-rpc.js (só RPC, tokens reusados) | supabase-portal.js (login + RPC, padrão)
set -eu
D=$HOME/carga-mobimedical/mobimedical
: "${ANON_KEY:?defina ANON_KEY (chave publicável da homologação)}"
: "${SENHA:?defina SENHA (senha dos usuários de carga)}"
mkdir -p $D/out && chmod 777 $D/out
SCRIPT=${SCRIPT:-supabase-portal.js}
nome=${SCRIPT%.js}
for perfil in ${RODADAS:-1x 20x}; do
  docker run --rm --cpus=${K6_CPUS:-2} -v $D/k6:/k6:ro -v $D/out:/out grafana/k6:1.3.0 run -q \
    -e PERFIL=$perfil -e DURACAO=${DURACAO:-3m} -e ANON_KEY="$ANON_KEY" -e SENHA="$SENHA" \
    --summary-export /out/$nome-$perfil.json /k6/$SCRIPT > $D/out/$nome-$perfil.txt 2>&1 || true
done
echo fim
