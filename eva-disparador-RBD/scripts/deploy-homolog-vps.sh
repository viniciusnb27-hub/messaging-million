#!/usr/bin/env bash
# Publica a Eva de HOMOLOGAÇÃO na VPS (dados fictícios, banco tvgxoxlpdpwxbndlncdy).
#
# Separado da produção de propósito:
# - imagem eva-web-homolog:<sha>, container eva-homolog-<sha12>;
# - label com.yatta.eva.role=homolog-web (os scripts da produção procuram
#   com.yatta.eva.role=web e nunca enxergam este container);
# - runtime.env próprio em /opt/evadisparador/homolog/runtime.env, que precisa
#   apontar para o projeto de homologação e manter efeitos externos desligados;
# - rota Traefik própria (eva-homolog.yml); o arquivo da produção não é tocado.
# Não sobe scheduler nem worker da fila.
set -Eeuo pipefail

release_sha="${1:?Uso: deploy-homolog-vps.sh <sha de 40 caracteres>}"
[[ "$release_sha" =~ ^[0-9a-f]{40}$ ]] || { echo "SHA inválido." >&2; exit 64; }

readonly PRODUCTION_REF="cuzhggjtfamlhdvbzafj"
readonly HOMOLOG_REF="tvgxoxlpdpwxbndlncdy"

eva_root="${EVA_ROOT:-/opt/evadisparador}"
release_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
runtime_env="${EVA_HOMOLOG_RUNTIME_ENV:-${eva_root}/homolog/runtime.env}"
network_name="${EVA_FRONTEND_NETWORK:-easypanel}"
config_dir="${EVA_TRAEFIK_CONFIG_DIR:-/etc/easypanel/traefik/config}"
route_file="${config_dir}/eva-homolog.yml"
short_sha="${release_sha:0:12}"
image="eva-web-homolog:${release_sha}"
container="eva-homolog-${short_sha}"

[[ "$(git -C "$release_dir" rev-parse HEAD)" == "$release_sha" ]] || {
  echo "O script precisa rodar de dentro do worktree do SHA ${release_sha}." >&2
  exit 1
}
[[ -r "$runtime_env" ]] || { echo "Falta ${runtime_env}." >&2; exit 1; }

read_env_value() {
  sed -n "s/^${1}=//p" "$runtime_env" | tail -n 1 | tr -d '\r'
}

# Trava: o runtime da homologação nunca aponta para a produção.
if grep -qi "$PRODUCTION_REF" "$runtime_env"; then
  echo "TRAVA_HOMOLOG: ${runtime_env} cita o projeto de produção." >&2
  exit 2
fi
vite_url="$(read_env_value VITE_SUPABASE_URL)"
vite_key="$(read_env_value VITE_SUPABASE_PUBLISHABLE_KEY)"
[[ "$vite_url" == "https://${HOMOLOG_REF}.supabase.co" ]] || {
  echo "TRAVA_HOMOLOG: VITE_SUPABASE_URL precisa ser https://${HOMOLOG_REF}.supabase.co." >&2
  exit 2
}
[[ -n "$vite_key" ]] || { echo "Falta VITE_SUPABASE_PUBLISHABLE_KEY." >&2; exit 1; }
[[ "$(read_env_value SUPABASE_URL)" == "$vite_url" ]] || {
  echo "TRAVA_HOMOLOG: SUPABASE_URL precisa ser igual a VITE_SUPABASE_URL." >&2
  exit 2
}
[[ "$(read_env_value EVA_PATIENT_HOST)" == paciente-homolog.yattatecnologia.com ]] || {
  echo "Falta EVA_PATIENT_HOST=paciente-homolog.yattatecnologia.com em ${runtime_env}." >&2
  exit 1
}
[[ "$(read_env_value OUTBOUND_MESSAGES_ENABLED)" == false ]] || {
  echo "TRAVA_HOMOLOG: OUTBOUND_MESSAGES_ENABLED precisa ser false." >&2
  exit 2
}
[[ "$(read_env_value MCP_ENABLED)" == false ]] || {
  echo "TRAVA_HOMOLOG: MCP_ENABLED precisa ser false." >&2
  exit 2
}

# Confere a VPS antes do build: a rota só é instalada no fim, com sudo sem senha.
docker network inspect "$network_name" >/dev/null 2>&1 || {
  echo "Rede Docker ${network_name} não existe." >&2
  exit 1
}
[[ -d "$config_dir" ]] || { echo "Diretório do Traefik ${config_dir} não existe." >&2; exit 1; }
sudo -n true 2>/dev/null || {
  echo "O usuário $(id -un) precisa de sudo sem senha para instalar ${route_file}." >&2
  exit 1
}

if ! docker image inspect "$image" >/dev/null 2>&1; then
  docker build \
    --build-arg "GIT_SHA=${release_sha}" \
    --build-arg "VITE_SUPABASE_URL=${vite_url}" \
    --build-arg "VITE_SUPABASE_PUBLISHABLE_KEY=${vite_key}" \
    --build-arg "VITE_EVA_RELEASE_SHA=${release_sha}" \
    --label "com.yatta.eva.environment=homolog" \
    --label "com.yatta.eva.release=${release_sha}" \
    --tag "$image" \
    "$release_dir"
fi

previous="$(docker ps --filter label=com.yatta.eva.role=homolog-web --format '{{.Names}}' | grep -vx "$container" || true)"

docker rm -f "$container" >/dev/null 2>&1 || true
docker run -d \
  --name "$container" \
  --restart unless-stopped \
  --env-file "$runtime_env" \
  --env MCP_ENABLED=false \
  --env OUTBOUND_MESSAGES_ENABLED=false \
  --network "$network_name" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  --cap-drop ALL \
  --security-opt no-new-privileges:true \
  --label com.yatta.eva.role=homolog-web \
  --label com.yatta.eva.environment=homolog \
  --label "com.yatta.eva.release=${release_sha}" \
  "$image" >/dev/null

for _ in $(seq 1 60); do
  if docker exec "$container" node -e \
    "fetch('http://127.0.0.1:3000/readyz').then((r) => process.exit(r.ok && r.headers.get('x-eva-release') === '${release_sha}' ? 0 : 1)).catch(() => process.exit(1))"; then
    ready=true
    break
  fi
  sleep 2
done
[[ "${ready:-false}" == true ]] || {
  echo "Container ${container} não ficou pronto; a rota antiga continua." >&2
  docker rm -f "$container" >/dev/null 2>&1 || true
  exit 1
}

tmp_route="$(mktemp)"
sed "s/__HOMOLOG_CONTAINER__/${container}/" "${release_dir}/deploy/traefik-eva-homolog.yml" >"$tmp_route"
sudo -n install -m 640 "$tmp_route" "$route_file"
rm -f "$tmp_route"

# Mantém só o container anterior mais recente parado, para voltar rápido.
for old in $previous; do
  docker stop "$old" >/dev/null 2>&1 || true
done

echo "Homologação publicada: ${container} (${release_sha})."
