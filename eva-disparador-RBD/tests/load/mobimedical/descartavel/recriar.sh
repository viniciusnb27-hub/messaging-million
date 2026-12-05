#!/bin/sh
docker rm -f carga-pg20x >/dev/null 2>&1
PW=$(head -c 18 /dev/urandom | base64 | tr -dc A-Za-z0-9)
docker run -d --name carga-pg20x --network none --cpus=4 --memory=36g --memory-swap=36g --tmpfs /var/lib/postgresql/data:size=24g,mode=0777 -e POSTGRES_PASSWORD=$PW public.ecr.aws/supabase/postgres:17.6.1.171 postgres -c shared_buffers=8GB -c work_mem=16MB -c maintenance_work_mem=1GB -c wal_level=minimal -c max_wal_senders=0 -c archive_mode=off -c max_wal_size=2GB -c fsync=off -c synchronous_commit=off -c full_page_writes=off >/dev/null
until docker exec carga-pg20x pg_isready -U postgres -q 2>/dev/null && [ "$(docker inspect -f '{{.State.Health.Status}}' carga-pg20x)" = healthy ]; do sleep 2; done
rm -f ~/carga-20x/falhas.log
