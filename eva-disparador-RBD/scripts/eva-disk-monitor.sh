#!/usr/bin/env bash
set -euo pipefail

mount_point="${EVA_DISK_MOUNT_POINT:-/}"
warning_threshold="${EVA_DISK_WARNING_PERCENT:-75}"
critical_threshold="${EVA_DISK_CRITICAL_PERCENT:-85}"
state_dir="${EVA_MONITOR_STATE_DIR:-/var/lib/eva-monitor}"
state_file="${state_dir}/disk-health.json"

usage="$(df -P "$mount_point" | awk 'NR == 2 { gsub(/%/, "", $5); print $5 }')"
[[ "$usage" =~ ^[0-9]+$ ]] || { echo "Unable to read disk usage." >&2; exit 2; }

status="ok"
priority="user.info"
exit_code=0
if (( usage >= critical_threshold )); then
  status="critical"
  priority="user.crit"
  exit_code=1
elif (( usage >= warning_threshold )); then
  status="warning"
  priority="user.warning"
fi

install -d -m 0750 "$state_dir"
temp_file="$(mktemp "${state_file}.XXXXXX")"
printf '{"status":"%s","usage_percent":%d,"warning_percent":%d,"critical_percent":%d,"checked_at":"%s"}\n' \
  "$status" "$usage" "$warning_threshold" "$critical_threshold" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  >"$temp_file"
chmod 0640 "$temp_file"
mv -f "$temp_file" "$state_file"

logger --priority "$priority" --tag eva-disk-monitor \
  "status=${status} usage_percent=${usage} warning_percent=${warning_threshold} critical_percent=${critical_threshold}"

echo "EVA disk status: ${status} (${usage}%)."
exit "$exit_code"
