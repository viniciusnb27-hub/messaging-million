#!/usr/bin/env bash
set -euo pipefail

environment="${1:?Usage: configure-fruto-observability.sh <staging|production>}"
case "$environment" in
  staging|production) ;;
  *) echo "Environment must be staging or production." >&2; exit 64 ;;
esac

eva_root="${EVA_ROOT:-/opt/evadisparador}"
compose_env="${EVA_COMPOSE_ENV:-${eva_root}/compose.env}"
[[ -r "$compose_env" ]] || { echo "Missing compose environment file." >&2; exit 1; }

set -a
# shellcheck disable=SC1090
source "$compose_env"
set +a

runtime_var="EVA_$(tr '[:lower:]' '[:upper:]' <<<"$environment")_RUNTIME_ENV_FILE"
runtime_env="${!runtime_var:-${eva_root}/${environment}/runtime.env}"
[[ -r "$runtime_env" && -w "$runtime_env" ]] || { echo "Production runtime environment is not writable." >&2; exit 1; }

IFS= read -r observability_key
[[ -n "$observability_key" ]] || { echo "Missing Fruto observability key." >&2; exit 1; }

temporary_file="$(mktemp "${runtime_env}.XXXXXX")"
trap 'rm -f "$temporary_file"' EXIT
awk -v value="$observability_key" '
  index($0, "FRUTO_OBSERVABILITY_KEY=") == 1 { print "FRUTO_OBSERVABILITY_KEY=" value; found = 1; next }
  { print }
  END { if (!found) print "FRUTO_OBSERVABILITY_KEY=" value }
' "$runtime_env" >"$temporary_file"
chmod --reference="$runtime_env" "$temporary_file"
mv "$temporary_file" "$runtime_env"
trap - EXIT

echo "Fruto observability credential configured for ${environment}."
