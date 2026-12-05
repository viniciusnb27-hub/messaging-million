#!/bin/sh
# Sobe simulador + BFF de carga isolados (rede carga-net, sem porta publicada).
set -eu
IMG=${IMG:-eva-web:bde57ac2b013dda49a9d4ebbe59772f907c24556}
LAT=${SIM_LATENCY_MS:-200}
D=$HOME/carga-mobimedical/mobimedical
docker network inspect carga-net >/dev/null 2>&1 || docker network create --internal carga-net >/dev/null
docker rm -f carga-sim carga-bff >/dev/null 2>&1 || true
[ -f $D/sim/tls.key ] || openssl req -x509 -newkey rsa:2048 -nodes -days 7 -subj /CN=carga-sim -keyout $D/sim/tls.key -out $D/sim/tls.crt 2>/dev/null
chmod 644 $D/sim/tls.key
docker run -d --name carga-sim --network carga-net --cpus=1 --memory=512m \
  -e SIM_LATENCY_MS=$LAT -e PORT=8443 -e SIM_TLS_CERT=/sim/tls.crt -e SIM_TLS_KEY=/sim/tls.key -v $D/sim:/sim:ro --entrypoint node $IMG /sim/supabase-sim.mjs >/dev/null
PEPPER=$(head -c 36 /dev/urandom | base64 | tr -d '\n')
ENC=$(head -c 32 /dev/urandom | base64 | tr -d '\n')
docker run -d --name carga-bff --network carga-net --cpus=${BFF_CPUS:-1} --memory=1g \
  -e NODE_ENV=production -e PORT=3000 -e HOST=0.0.0.0 \
  -e SUPABASE_URL=https://carga-sim:8443 -e VITE_SUPABASE_URL=https://carga-sim:8443 \
  -e SUPABASE_PUBLISHABLE_KEY=sb_publishable_sim -e EVA_PATIENT_AUTH_PUBLISHABLE_KEY=sb_publishable_sim \
  -e EVA_PATIENT_AUTH_SERVICE_KEY=sb_secret_sim -e SUPABASE_SERVICE_ROLE_KEY=sb_secret_sim \
  -e EVA_PATIENT_AUTH_ENABLED=true -e EVA_PATIENT_AUTH_PEPPER="$PEPPER" -e EVA_PATIENT_AUTH_ENCRYPTION_KEY="$ENC" \
  -e EVA_PATIENT_HOST=app.mobimedical.com.br -e NODE_TLS_REJECT_UNAUTHORIZED=0 -e EVA_EXTERNAL_EFFECTS=false -e EXTERNAL_EFFECTS=false \
  -e OUTBOUND_MESSAGES_ENABLED=false -e EMAIL_OUTBOUND_ENABLED=false -e EVA_ASAAS_CHECKOUT_ENABLED=false \
  -e MCP_ENABLED=false $IMG >/dev/null
sleep 4
docker run --rm --network carga-net --cpus=0.5 curlimages/curl:8.10.1 -s -o /dev/null -w "planos %{http_code}\n" -H "host: app.mobimedical.com.br" -H "x-forwarded-proto: https" http://carga-bff:3000/planos || true
docker logs --tail 5 carga-bff
