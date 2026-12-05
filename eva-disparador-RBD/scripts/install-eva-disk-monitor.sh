#!/usr/bin/env bash
set -euo pipefail

[[ "${EUID}" -eq 0 ]] || { echo "Run this installer as root." >&2; exit 1; }

repo_dir="${EVA_REPO_DIR:-/opt/evadisparador/app}"
install -o root -g root -m 0755 \
  "$repo_dir/scripts/eva-disk-monitor.sh" \
  /usr/local/sbin/eva-disk-monitor
install -o root -g root -m 0644 \
  "$repo_dir/deploy/systemd/eva-disk-monitor.service" \
  /etc/systemd/system/eva-disk-monitor.service
install -o root -g root -m 0644 \
  "$repo_dir/deploy/systemd/eva-disk-monitor.timer" \
  /etc/systemd/system/eva-disk-monitor.timer
install -d -o root -g root -m 0750 /var/lib/eva-monitor

systemctl daemon-reload
systemctl enable --now eva-disk-monitor.timer
systemctl start eva-disk-monitor.service || true
systemctl is-enabled eva-disk-monitor.timer
systemctl is-active eva-disk-monitor.timer
