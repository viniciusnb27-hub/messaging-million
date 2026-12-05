#!/usr/bin/env bash
set -euo pipefail

expected_release="${1:?Usage: verify-production-vps.sh <40-character-git-sha>}"
[[ "$expected_release" =~ ^[0-9a-f]{40}$ ]] || exit 64

eva_root="${EVA_ROOT:-/opt/evadisparador}"
proxy_container="${EVA_PROXY_CONTAINER:-evadisparador-production-stable}"
proxy_config="${EVA_PROXY_CONFIG:-${eva_root}/stable-proxy/Caddyfile}"
public_url="${EVA_PUBLIC_READY_URL:-https://crm.yattatecnologia.com/readyz}"
patient_release_url="${EVA_PATIENT_RELEASE_URL:-https://app.mobimedical.com.br/releasez}"
clinic_callback_code="VERIFY${expected_release:0:12}"
clinic_callback_url="${EVA_CLINIC_CALLBACK_URL:-https://crm.yattatecnologia.com/cliente/saude?consultation_code=${clinic_callback_code}&status=CANCELED}"
clinic_callback_location="${EVA_CLINIC_CALLBACK_LOCATION:-https://app.mobimedical.com.br/cliente/saude?consultation_code=${clinic_callback_code}&status=CANCELED}"
state_dir="${eva_root}/production/releases"
active_release="$(tr -d '\r\n' <"${state_dir}/active-release")"
active_web="$(tr -d '\r\n' <"${state_dir}/active-container")"
active_scheduler="$(tr -d '\r\n' <"${state_dir}/active-scheduler")"

[[ "$active_release" == "$expected_release" ]] || {
  echo "Active release ${active_release} does not match ${expected_release}." >&2
  exit 1
}
[[ "$(docker inspect --format '{{.State.Health.Status}}' "$active_web")" == healthy ]]
[[ "$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$active_web")" == "$expected_release" ]]
[[ "$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.role"}}' "$active_web")" == web ]]
[[ "$(docker inspect --format '{{.State.Health.Status}}' "$active_scheduler")" == healthy ]]
[[ "$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "$active_scheduler")" == "$expected_release" ]]
[[ "$(docker inspect --format '{{index .Config.Labels "com.yatta.eva.role"}}' "$active_scheduler")" == scheduler ]]
[[ "$(docker image inspect --format '{{index .Config.Labels "com.yatta.eva.release"}}' "eva-web:${expected_release}")" == "$expected_release" ]]
if [[ "${EVA_RETIRE_PRIVATE_LLM:-false}" == true ]]; then
  runtime_env="${EVA_FRONTEND_RUNTIME_ENV:-${eva_root}/production/runtime.env}"
  scheduler_env="${EVA_SCHEDULER_RUNTIME_ENV:-${eva_root}/production/scheduler.env}"
  [[ -f "$runtime_env" && ! -L "$runtime_env" ]]
  for env_file in "$runtime_env" "$scheduler_env"; do
    [[ "$env_file" == "$runtime_env" || -e "$env_file" ]] || continue
    [[ -f "$env_file" && ! -L "$env_file" ]]
    awk '
      /^EVA_LLM_CHAT_MODE=/ {
        count++
        sub(/\r$/, "")
        if ($0 == "EVA_LLM_CHAT_MODE=disabled") valid++
      }
      END { exit !(count == 1 && valid == 1) }
    ' "$env_file"
  done
fi
for container in "$active_web" "$active_scheduler"; do
  docker inspect "$container" --format '{{range .Config.Env}}{{println .}}{{end}}' \
    | grep -Fx 'EVA_LLM_CHAT_MODE=disabled' >/dev/null
done
docker exec "$active_web" node -e '
  fetch("http://127.0.0.1:3000/api/eva-llm/chat", {
    method: "POST",
    headers: { "content-type": "application/json", host: "crm.yattatecnologia.com" },
    body: JSON.stringify({ message: "SYNTHETIC_RETIRED_LLM_CHECK" }),
  }).then(async (response) => {
    const body = await response.json();
    process.exit(response.status === 503 && body.error === "llm_chat_not_enabled" ? 0 : 1);
  }).catch(() => process.exit(1));
'
[[ "$(awk '$1 == "reverse_proxy" { split($2, target, ":"); print target[1]; exit }' "$proxy_config")" == "$active_web" ]]
docker exec "$proxy_container" caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null

headers="$(mktemp)"
callback_body="$(mktemp)"
trap 'rm -f "$headers" "$callback_body"' EXIT
curl --fail --silent --show-error --max-time 20 --dump-header "$headers" --output /dev/null "$public_url"
tr -d '\r' <"$headers" | grep -Fxi "x-eva-release: ${expected_release}" >/dev/null
curl --fail --silent --show-error --max-time 20 --dump-header "$headers" --output /dev/null "$patient_release_url"
tr -d '\r' <"$headers" | grep -Fxi "x-eva-release: ${expected_release}" >/dev/null
callback_status="$(curl --silent --show-error --max-time 20 --dump-header "$headers" --output "$callback_body" --write-out '%{http_code}' "$clinic_callback_url")"
[[ "$callback_status" == 302 ]] || {
  echo "Clinic callback returned HTTP ${callback_status}; expected 302." >&2
  exit 1
}
tr -d '\r' <"$headers" | grep -Fxi "location: ${clinic_callback_location}" >/dev/null
tr -d '\r' <"$headers" | grep -Fxi "content-type: text/plain; charset=utf-8" >/dev/null
[[ "$(<"$callback_body")" == "Redirecting to patient portal." ]] || {
  echo "Clinic callback did not return the proxy-safe redirect body." >&2
  exit 1
}

running_web="$(docker ps --filter label=com.yatta.eva.role=web --format '{{.Names}}' | wc -l)"
running_scheduler="$(docker ps --filter label=com.yatta.eva.role=scheduler --format '{{.Names}}' | wc -l)"
[[ "$running_web" -eq 1 ]] || { echo "Expected one managed EVA web container; found ${running_web}." >&2; exit 1; }
[[ "$running_scheduler" -eq 1 ]] || { echo "Expected one managed EVA scheduler; found ${running_scheduler}." >&2; exit 1; }

echo "EVA ${expected_release} is healthy, public, and uniquely active with its matching scheduler."
