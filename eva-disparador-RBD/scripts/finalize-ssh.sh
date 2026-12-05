#!/usr/bin/env bash
set -euo pipefail

# Run as root only after an independent successful SSH login as deploy.
if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run this finalizer as root." >&2
  exit 1
fi

install -d -m 755 /etc/ssh/sshd_config.d
cat >/etc/ssh/sshd_config.d/99-eva-hardening.conf <<'EOF'
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
PubkeyAuthentication yes
X11Forwarding no
AllowUsers deploy
EOF

sshd -t
systemctl reload ssh || systemctl reload sshd
echo "Root and password SSH login are now disabled. Keep the current root session open until deploy SSH is reconfirmed."
