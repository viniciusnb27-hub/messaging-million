#!/bin/sh
# Matriz de carga do BFF do portal contra o Supabase simulado (roda na VPS).
# Cada rodada sobe o simulador com uma latência, roda o k6 e grava o resumo
# em out/bff-<perfil>-<latência>ms.json e o uso de CPU do BFF em out/*.cpu.
#   sh rodar-bff.sh            (matriz padrão)
#   RODADAS="20x:5" sh rodar-bff.sh
set -eu
D=$HOME/carga-mobimedical/mobimedical
RODADAS=${RODADAS:-"1x:200 20x:200 20x:5 rampa:5"}
for r in $RODADAS; do
  perfil=${r%%:*}; lat=${r##*:}
  SIM_LATENCY_MS=$lat sh $D/subir-bff.sh >/dev/null
  ( while docker inspect carga-bff >/dev/null 2>&1; do
      docker stats --no-stream --format '{{.CPUPerc}} {{.MemUsage}}' carga-bff; sleep 5; done ) > $D/out/bff-$perfil-${lat}ms.cpu 2>/dev/null &
  stats=$!
  docker run --rm --network carga-net --cpus=2 -v $D/k6:/k6:ro -v $D/out:/out grafana/k6:1.3.0 run -q \
    -e PERFIL=$perfil -e DURACAO=${DURACAO:-2m} -e APP_URL=http://carga-bff:3000 \
    --summary-export /out/bff-$perfil-${lat}ms.json /k6/bff-portal.js > $D/out/bff-$perfil-${lat}ms.txt 2>&1 || true
  kill $stats 2>/dev/null || true
  docker exec carga-sim node -e "fetch('https://localhost:8443/__stats').then(r=>r.text()).then(console.log)" > $D/out/bff-$perfil-${lat}ms.sim 2>/dev/null || true
done
docker rm -f carga-sim carga-bff >/dev/null 2>&1 || true
echo fim
