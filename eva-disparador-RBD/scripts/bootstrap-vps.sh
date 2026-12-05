#!/usr/bin/env bash
set -euo pipefail

# Run once as root from an interactive terminal. It deliberately does not
# disable root login: test the deploy account first, then run finalize-ssh.sh.
deploy_user="${1:-deploy}"
eva_root="${EVA_ROOT:-/opt/evadisparador}"
shared_network="${EVA_SHARED_DOCKER_NETWORK:-evadisparador-shared}"
proxy_route_fragment="${EVA_PROXY_ROUTE_FRAGMENT_HOST_PATH:-${eva_root}/shared/proxy/evadisparador.routes.caddy}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run this bootstrap as root." >&2
  exit 1
fi

read -r -p "Paste the public Ed25519 key for ${deploy_user}: " public_key
if [[ ! "$public_key" =~ ^ssh-ed25519[[:space:]] ]]; then
  echo "Only an Ed25519 public key is accepted." >&2
  exit 1
fi

if ! id "$deploy_user" >/dev/null 2>&1; then
  adduser --disabled-password --gecos "" "$deploy_user"
fi

install -d -m 700 -o "$deploy_user" -g "$deploy_user" "/home/$deploy_user/.ssh"
install -m 600 -o "$deploy_user" -g "$deploy_user" /dev/null "/home/$deploy_user/.ssh/authorized_keys"
grep -qxF "$public_key" "/home/$deploy_user/.ssh/authorized_keys" || echo "$public_key" >>"/home/$deploy_user/.ssh/authorized_keys"

if command -v docker >/dev/null 2>&1; then
  usermod -aG docker "$deploy_user"
  if ! docker network inspect "$shared_network" >/dev/null 2>&1; then
    docker network create "$shared_network" >/dev/null
  fi
fi

install -d -m 750 -o "$deploy_user" -g "$deploy_user" "$eva_root"
install -d -m 750 -o "$deploy_user" -g "$deploy_user" "$eva_root/app"
install -d -m 700 -o "$deploy_user" -g "$deploy_user" "$eva_root/staging" "$eva_root/production"
install -d -m 750 -o "$deploy_user" -g "$deploy_user" "$(dirname "$proxy_route_fragment")"
install -m 600 -o "$deploy_user" -g "$deploy_user" /dev/null "$proxy_route_fragment"

echo "Bootstrap complete. In a second terminal, verify: ssh ${deploy_user}@<vps-host>"
echo "Repository target: ${eva_root}/app"
echo "Shared Docker network: ${shared_network}"
echo "Proxy route fragment placeholder: ${proxy_route_fragment}"
echo "Attach the shared Caddy container to that network before the first deploy."
echo "Only after it succeeds, run scripts/finalize-ssh.sh as root."
