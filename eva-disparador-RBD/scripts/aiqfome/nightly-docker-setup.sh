#!/usr/bin/env bash
# Preparo reproduzivel e SEM sudo do coletor noturno do Aiqfome, em container Docker.
# Complementa nightly-host-setup.sh (caminho root + systemd, para host dedicado).
# Nada aqui liga coleta: o env criado tem os ACKs e o segredo em branco, e nenhum
# timer/cron e instalado. Rode a partir de um checkout do repositorio.
set -euo pipefail

usage() {
  cat <<'EOF'
Uso: nightly-docker-setup.sh MODO [--city CHAVE]... [--max-stores N]

MODO:
  --preflight   So le o estado: docker, imagem, env, pasta de estado.
  --apply       Constroi a imagem local e cria o env (0600, em branco) e a pasta de estado.
                Nao executa coleta, nao instala timer, nao define segredo.
  --test        Roda os testes offline do coletor dentro do container, sem rede.
  --print-run   Imprime o comando exato para coletar (use com --city).

Opcoes:
  --city CHAVE  Cidade a coletar, ex. maringa-PR (repita para mais de uma; ate 10).
  --max-stores N  Teto de lojas por cidade (1-2000; padrao 20).

Variaveis opcionais: EVA_AIQFOME_HOME (padrao $HOME/.eva-aiqfome).
EOF
}

mode=""
cities=()
max_stores=""
while (($#)); do
  case "$1" in
    --preflight|--apply|--test|--print-run) mode="${1#--}" ;;
    --city) cities+=("${2:?--city exige um valor}"); shift ;;
    --max-stores) max_stores="${2:?--max-stores exige um valor}"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Argumento desconhecido: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
[[ -n "$mode" ]] || { usage >&2; exit 2; }
for city in ${cities[@]+"${cities[@]}"}; do
  [[ "$city" =~ ^[a-z0-9-]+-[A-Za-z]{2}$ ]] || { echo "cidade invalida (use ex. maringa-PR): $city" >&2; exit 2; }
done
[[ -z "$max_stores" || "$max_stores" =~ ^[0-9]{1,4}$ ]] || { echo "--max-stores deve ser numero" >&2; exit 2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
worker="$repo_root/scripts/aiqfome/nightly-catalog-worker.py"
[[ -f "$worker" ]] || { echo "worker nao encontrado em $worker" >&2; exit 2; }
home_dir="${EVA_AIQFOME_HOME:-$HOME/.eva-aiqfome}"
env_file="$home_dir/nightly.env"
state_dir="$home_dir/state"
# Tag derivada do conteudo do worker: imagem imutavel por versao do codigo.
worker_hash="$(sha256sum "$worker" | cut -c1-12)"
image="eva-aiqfome-nightly:$worker_hash"

command -v docker >/dev/null || { echo "docker nao encontrado no PATH" >&2; exit 2; }

env_template() {
  cat <<'EOF'
# Preencha so apos o OK do dono. Em branco = coleta e envio desligados.
AIQFOME_NIGHTLY_BRIDGE_URL=https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/aiqfome-catalog-sync
AIQFOME_NIGHTLY_SOURCE_ACK=
AIQFOME_NIGHTLY_BRIDGE_ACK=
AIQFOME_NIGHTLY_FULL_SCOPE_ACK=
AIQFOME_CATALOG_SYNC_SECRET=
# Opcional: cidades padrao (ou use --city no comando). Ex.: maringa-PR,londrina-PR
AIQFOME_NIGHTLY_CITIES=
EOF
}

build_image() {
  docker build -q -t "$image" -f - "$repo_root/scripts/aiqfome" <<'EOF'
FROM python:3.12-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends curl tzdata ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY . /app/scripts/aiqfome/
ENV PYTHONDONTWRITEBYTECODE=1 TZ=America/Sao_Paulo
WORKDIR /app
ENTRYPOINT ["python3", "/app/scripts/aiqfome/nightly-catalog-worker.py"]
EOF
}

run_args() {
  local args=(run --state /state --enable-public-source --enable-bridge --canary)
  local city
  for city in ${cities[@]+"${cities[@]}"}; do args+=(--city "$city"); done
  [[ -z "$max_stores" ]] || args+=(--max-stores-per-city "$max_stores")
  printf '%s ' "${args[@]}"
}

case "$mode" in
  preflight)
    echo "docker: $(docker --version)"
    docker info >/dev/null 2>&1 && echo "daemon: ok" || { echo "daemon: INACESSIVEL (sem permissao ou parado)"; exit 1; }
    docker image inspect "$image" >/dev/null 2>&1 && echo "imagem: $image presente" || echo "imagem: $image ausente (--apply constroi)"
    [[ -f "$env_file" ]] && echo "env: $env_file (modo $(stat -c %a "$env_file"))" || echo "env: ausente (--apply cria em branco)"
    [[ -d "$state_dir" ]] && echo "estado: $state_dir" || echo "estado: ausente (--apply cria)"
    if [[ -f "$env_file" ]]; then
      gates=closed
      grep -q '^AIQFOME_NIGHTLY_SOURCE_ACK=.\+' "$env_file" && grep -q '^AIQFOME_NIGHTLY_BRIDGE_ACK=.\+' "$env_file" \
        && grep -q '^AIQFOME_CATALOG_SYNC_SECRET=.\+' "$env_file" && gates=open
      echo "gates: $gates"
    fi
    ;;
  apply)
    mkdir -p "$state_dir"
    chmod 700 "$home_dir" "$state_dir"
    if [[ ! -e "$env_file" ]]; then
      (umask 077 && env_template > "$env_file")
      echo "criado: $env_file (em branco; 0600)"
    else
      echo "mantido: $env_file"
    fi
    build_image >/dev/null
    echo "imagem: $image"
    echo "Nada foi ligado. Proximo passo: --print-run --city <cidade>"
    ;;
  test)
    build_image >/dev/null
    docker run --rm --network none --entrypoint python3 "$image" /app/scripts/aiqfome/test-nightly-parsers.py
    docker run --rm --network none --entrypoint python3 "$image" /app/scripts/aiqfome/test-nightly-catalog-worker.py
    docker run --rm --network none --entrypoint python3 "$image" /app/scripts/aiqfome/test-nightly-canary.py
    ;;
  print-run)
    cat <<EOF
docker run --rm --name eva-aiqfome-nightly --user "\$(id -u):\$(id -g)" \\
  --env-file "$env_file" -v "$state_dir:/state" \\
  --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges \\
  --memory 256m --cpus 0.2 \\
  $image $(run_args)
EOF
    ;;
esac
