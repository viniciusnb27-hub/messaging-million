#!/usr/bin/env bash
set -euo pipefail

[[ "${EUID}" -eq 0 ]] || {
  echo "Run this installer as root." >&2
  exit 1
}

repo_dir="${EVA_REPO_DIR:-/opt/evadisparador/app}"
config_dir="${TRAEFIK_DYNAMIC_CONFIG_DIR:-/etc/easypanel/traefik/config}"
routers_file="${EVA_TRAEFIK_ROUTERS_FILE:-${config_dir}/yatta-products.yaml}"
middleware_source="${repo_dir}/deploy/traefik-eva-security.yml"
middleware_target="${config_dir}/eva-security.yml"

[[ -r "$middleware_source" ]] || { echo "Missing $middleware_source" >&2; exit 1; }
[[ -r "$routers_file" ]] || { echo "Missing $routers_file" >&2; exit 1; }

timestamp="$(date -u +%Y%m%dT%H%M%SZ)"
cp -a "$routers_file" "${routers_file}.bak-eva-security-${timestamp}"
install -o root -g root -m 0644 "$middleware_source" "$middleware_target"

python3 - "$routers_file" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
lines = text.splitlines()

required = {
    "yatta-crm-https": [
        "eva-security-headers",
        "eva-request-limits",
        "eva-rate-limit",
    ],
}

for router, middlewares in required.items():
    start_marker = f"    {router}:"
    try:
        start = lines.index(start_marker)
    except ValueError as exc:
        raise SystemExit(f"Router not found: {router}") from exc

    end = len(lines)
    for index in range(start + 1, len(lines)):
        line = lines[index]
        if line.startswith("    ") and not line.startswith("      "):
            end = index
            break

    block = lines[start:end]
    if any(line.strip() == "middlewares:" for line in block):
        missing = [name for name in middlewares if f"        - {name}" not in block]
        if missing:
            raise SystemExit(f"Router {router} already has unmanaged middleware configuration")
        continue

    service_offset = next(
        (offset for offset, line in enumerate(block) if line.startswith("      service:")),
        None,
    )
    if service_offset is None:
        raise SystemExit(f"Service binding not found for router: {router}")

    insertion = ["      middlewares:", *[f"        - {name}" for name in middlewares]]
    absolute = start + service_offset
    lines[absolute:absolute] = insertion

path.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

grep -q 'eva-security-headers' "$routers_file"
grep -q 'eva-rate-limit' "$routers_file"

echo "EVA Traefik security configuration installed."
