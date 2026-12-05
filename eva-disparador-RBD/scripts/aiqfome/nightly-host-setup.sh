#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  nightly-host-setup.sh --preflight --source-root PACKAGE_DIR --expected-sha SHA
  nightly-host-setup.sh --apply     --source-root PACKAGE_DIR --expected-sha SHA

Preflight is read-only. Apply verifies the immutable package, provisions the
eva-aiqfome system account, installs code and disabled systemd units, and
reloads systemd. It never enables or starts the service or timer.
EOF
}

mode="preflight"
source_root=""
expected_sha=""
while (($#)); do
  case "$1" in
    --preflight) mode="preflight" ;;
    --apply) mode="apply" ;;
    --source-root) source_root="${2:-}"; shift ;;
    --expected-sha) expected_sha="${2:-}"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ -z "$source_root" || -z "$expected_sha" ]]; then
  usage >&2
  exit 2
fi
if [[ ! "$expected_sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "expected-sha must be a full lowercase Git SHA" >&2
  exit 2
fi
if [[ "$source_root" != /* || ! "$source_root" =~ ^/[A-Za-z0-9._/-]+$ || "$source_root" == *"/../"* ]]; then
  echo "source-root must be an absolute path without spaces or traversal" >&2
  exit 2
fi
[[ ! -L "$source_root" ]] || { echo "source-root must not be a symlink" >&2; exit 2; }

source_root="$(realpath -e "$source_root")"
install_root="/opt/eva-aiqfome/releases/$expected_sha"
if [[ ! "$source_root" =~ ^/[A-Za-z0-9._/-]+$ || "$source_root" == *"/../"* || "$source_root" == /home || "$source_root" == /home/* ]]; then
  echo "source-root must be an absolute package path outside /home" >&2
  exit 2
fi
if [[ "$(uname -s)" != Linux ]]; then
  echo "a Linux systemd host is required" >&2
  exit 2
fi
for command_name in sha256sum python3 curl systemctl systemd-analyze install groupadd useradd userdel groupdel getent realpath stat id passwd awk cmp; do
  command -v "$command_name" >/dev/null || { echo "required command missing: $command_name" >&2; exit 2; }
done

[[ -f "$source_root/AIQFOME_RELEASE_SHA" && -f "$source_root/SHA256SUMS" ]] || {
  echo "source-root is not a prepared Aiqfome release package" >&2
  exit 2
}
[[ "$source_root" != "$install_root" ]] || {
  echo "stage the immutable package outside its release install directory" >&2
  exit 2
}
actual_sha="$(cat "$source_root/AIQFOME_RELEASE_SHA")"
if [[ "$actual_sha" != "$expected_sha" ]]; then
  echo "package SHA does not match expected-sha" >&2
  exit 2
fi
python3 - "$source_root/SHA256SUMS" <<'PY'
import re
import sys

expected = {
    "scripts/aiqfome/nightly-catalog-worker.py",
    "scripts/aiqfome/nightly-catalog.service.template",
    "scripts/aiqfome/nightly-catalog.timer.template",
    "scripts/aiqfome/nightly-host-setup.sh",
    "scripts/aiqfome/nightly.env.example",
    "scripts/aiqfome/nightly-policy.example.json",
    "scripts/aiqfome/nightly-README.md",
}
seen = set()
for line in open(sys.argv[1], encoding="ascii"):
    match = re.fullmatch(r"[0-9a-f]{64}  ([A-Za-z0-9._/-]+)\n?", line)
    if not match or match.group(1) in seen:
        raise SystemExit("release checksum manifest is malformed or duplicated")
    seen.add(match.group(1))
if seen != expected:
    raise SystemExit("release checksum manifest does not cover the exact package file set")
PY
(
  cd "$source_root"
  sha256sum --status --check SHA256SUMS
) || { echo "release package checksum verification failed" >&2; exit 2; }
for source_dir in "$source_root" "$source_root/scripts" "$source_root/scripts/aiqfome"; do
  [[ -d "$source_dir" && ! -L "$source_dir" ]] || {
    echo "package directory must be a real directory: $source_dir" >&2
    exit 2
  }
  if [[ "$mode" == apply ]]; then
    [[ "$(stat -c '%U:%G' "$source_dir")" == root:root ]] || {
      echo "staged package directories must be owned by root:root: $source_dir" >&2
      exit 2
    }
    source_mode="$(stat -c '%a' "$source_dir")"
    (( (8#$source_mode & 0022) == 0 )) || {
      echo "staged package directories must not be group/world writable: $source_dir" >&2
      exit 2
    }
  fi
done
for required_file in \
  scripts/aiqfome/nightly-catalog-worker.py \
  scripts/aiqfome/nightly-catalog.service.template \
  scripts/aiqfome/nightly-catalog.timer.template \
  scripts/aiqfome/nightly.env.example; do
  [[ -r "$source_root/$required_file" ]] || { echo "release file missing: $required_file" >&2; exit 2; }
done
for package_path in AIQFOME_RELEASE_SHA SHA256SUMS \
  scripts/aiqfome/nightly-catalog-worker.py \
  scripts/aiqfome/nightly-catalog.service.template \
  scripts/aiqfome/nightly-catalog.timer.template \
  scripts/aiqfome/nightly-host-setup.sh \
  scripts/aiqfome/nightly.env.example \
  scripts/aiqfome/nightly-policy.example.json \
  scripts/aiqfome/nightly-README.md; do
  [[ -f "$source_root/$package_path" && ! -L "$source_root/$package_path" ]] || {
    echo "release path must be a regular file, not a symlink: $package_path" >&2
    exit 2
  }
  if [[ "$mode" == apply ]]; then
    [[ "$(stat -c '%U:%G' "$source_root/$package_path")" == root:root ]] || {
      echo "staged package file must be owned by root:root: $package_path" >&2
      exit 2
    }
    package_mode="$(stat -c '%a' "$source_root/$package_path")"
    (( (8#$package_mode & 0022) == 0 )) || {
      echo "staged package file must not be group/world writable: $package_path" >&2
      exit 2
    }
  fi
done

if [[ "$mode" == apply && "$(id -u)" != 0 ]]; then
  echo "--apply must run as root" >&2
  exit 2
fi

python3 - <<'PY'
import sqlite3
from zoneinfo import ZoneInfo
ZoneInfo("America/Sao_Paulo")
sqlite3.connect(":memory:").close()
PY
curl --version >/dev/null
systemd-analyze calendar '*-*-* 00:00:00 America/Sao_Paulo' >/dev/null

environment_file="/etc/eva/aiqfome-nightly.env"
account_state="not-provisioned"
validate_dedicated_account() {
  local nologin group_entry user_entry group_gid user_uid user_gid user_home user_shell password_state
  nologin="$(command -v nologin || true)"
  [[ -n "$nologin" ]] || { echo "nologin shell is required" >&2; return 2; }
  nologin="$(realpath -e "$nologin")"
  group_entry="$(getent group eva-aiqfome || true)"
  user_entry="$(getent passwd eva-aiqfome || true)"
  if [[ -n "$group_entry" ]]; then
    IFS=: read -r _ _ group_gid group_members <<< "$group_entry"
    [[ "$group_gid" =~ ^[0-9]+$ ]] && (( 10#$group_gid >= 100 && 10#$group_gid < 1000 )) || {
      echo "eva-aiqfome group must use a system GID from 100 through 999" >&2
      return 2
    }
    [[ -z "$group_members" ]] || {
      echo "eva-aiqfome group must not have supplementary members" >&2
      return 2
    }
  fi
  if [[ -n "$user_entry" ]]; then
    [[ -n "$group_entry" ]] || { echo "eva-aiqfome user exists without its dedicated group" >&2; return 2; }
    IFS=: read -r _ _ user_uid user_gid _ user_home user_shell <<< "$user_entry"
    [[ "$user_uid" =~ ^[0-9]+$ && "$user_gid" == "$group_gid" ]] && (( 10#$user_uid >= 100 && 10#$user_uid < 1000 )) || {
      echo "eva-aiqfome must use a dedicated system UID and primary group" >&2
      return 2
    }
    [[ "$user_home" == /nonexistent && -x "$user_shell" && "$(realpath -e "$user_shell")" == "$nologin" ]] || {
      echo "eva-aiqfome must have /nonexistent home and a nologin shell" >&2
      return 2
    }
    [[ "$(id -gn eva-aiqfome)" == eva-aiqfome && "$(id -Gn eva-aiqfome)" == eva-aiqfome ]] || {
      echo "eva-aiqfome must have only its dedicated primary group" >&2
      return 2
    }
    password_state="$(passwd -S eva-aiqfome | awk '{print $2}')"
    [[ "$password_state" == L || "$password_state" == NP ]] || {
      echo "eva-aiqfome must not have an enabled password" >&2
      return 2
    }
    account_state="provisioned-verified"
  elif [[ -n "$group_entry" ]]; then
    account_state="group-provisioned"
  fi
}

validate_environment_file() {
  if [[ -L "$environment_file" || ( -e "$environment_file" && ! -f "$environment_file" ) ]]; then
    echo "host environment path must be a regular non-symlink file" >&2
    return 2
  fi
  if [[ -f "$environment_file" ]]; then
    [[ "$(stat -c '%U:%G:%a' "$environment_file")" == root:eva-aiqfome:640 ]] || {
      echo "existing environment file must be root:eva-aiqfome mode 0640" >&2
      return 2
    }
  fi
}

validate_managed_directory() {
  local managed_dir="$1"
  [[ ! -L "$managed_dir" ]] || { echo "managed install path cannot be a symlink: $managed_dir" >&2; return 2; }
  if [[ -e "$managed_dir" ]]; then
    [[ -d "$managed_dir" && "$(stat -c '%U:%G' "$managed_dir")" == root:root ]] || {
      echo "managed install path must be a root-owned directory: $managed_dir" >&2
      return 2
    }
    managed_mode="$(stat -c '%a' "$managed_dir")"
    (( (8#$managed_mode & 0022) == 0 )) || {
      echo "managed install directories must not be group/world writable: $managed_dir" >&2
      return 2
    }
  fi
}

validate_dedicated_account
validate_environment_file
for managed_dir in /etc/eva /etc/systemd/system /opt /opt/eva-aiqfome /opt/eva-aiqfome/releases "$install_root"; do
  validate_managed_directory "$managed_dir"
done
if [[ -d "$install_root" ]]; then
  validate_managed_directory "$install_root/scripts"
  validate_managed_directory "$install_root/scripts/aiqfome"
  for filename in nightly-catalog-worker.py nightly-catalog.service.template nightly-catalog.timer.template nightly.env.example nightly-policy.example.json nightly-README.md; do
    installed_file="$install_root/scripts/aiqfome/$filename"
    [[ -f "$installed_file" && ! -L "$installed_file" && "$(stat -c '%U:%G:%a' "$installed_file")" == root:root:444 ]] || {
      echo "installed release file has unexpected type, owner, or mode: $installed_file" >&2
      exit 2
    }
    cmp -s "$source_root/scripts/aiqfome/$filename" "$installed_file" || {
      echo "installed release file does not match the validated package: $filename" >&2
      exit 2
    }
  done
fi
if [[ "$mode" == apply && -e "$install_root" ]]; then
  echo "immutable release path already exists; inspect it before choosing an install action" >&2
  exit 2
fi
for unit_path in /etc/systemd/system/eva-aiqfome-nightly.service /etc/systemd/system/eva-aiqfome-nightly.timer; do
  if [[ -e "$unit_path" || -L "$unit_path" ]]; then
    if [[ "$mode" == apply ]]; then
      echo "Aiqfome unit path already exists; inspect/remove it while disabled before install: $unit_path" >&2
      exit 2
    fi
    [[ -f "$unit_path" && ! -L "$unit_path" && "$(stat -c '%U:%G:%a' "$unit_path")" == root:root:644 ]] || {
      echo "existing Aiqfome unit must be a root-owned regular file with mode 0644: $unit_path" >&2
      exit 2
    }
  fi
done

aiqfome_timer_state="$(systemctl is-enabled eva-aiqfome-nightly.timer 2>/dev/null || true)"
for unit in eva-aiqfome-nightly.timer nightly-catalog.timer; do
  unit_state="$(systemctl is-enabled "$unit" 2>/dev/null || true)"
  if [[ "$unit_state" == enabled || "$unit_state" == enabled-runtime ]] || systemctl is-active --quiet "$unit"; then
    echo "Aiqfome timer is active or enabled; refusing to replace an activated unit: $unit" >&2
    exit 2
  fi
done
for unit in eva-aiqfome-nightly.service nightly-catalog.service; do
  if systemctl is-active --quiet "$unit"; then
    echo "Aiqfome service is active; refusing to replace an activated unit: $unit" >&2
    exit 2
  fi
done

if [[ "$mode" == preflight && -d "$install_root" ]]; then
  for template_and_unit in \
    "nightly-catalog.service.template eva-aiqfome-nightly.service" \
    "nightly-catalog.timer.template eva-aiqfome-nightly.timer"; do
    read -r template_name unit_name <<< "$template_and_unit"
    unit_path="/etc/systemd/system/$unit_name"
    [[ -f "$unit_path" && ! -L "$unit_path" && "$(stat -c '%U:%G:%a' "$unit_path")" == root:root:644 ]] || {
      echo "installed unit has unexpected type, owner, or mode: $unit_path" >&2
      exit 2
    }
    python3 - "$source_root/scripts/aiqfome/$template_name" "$install_root" <<'PY' | cmp -s - "$unit_path" || {
import sys
from pathlib import Path

template = Path(sys.argv[1]).read_text()
sys.stdout.write(template.replace("@EVA_ROOT@", sys.argv[2]))
PY
      echo "installed unit does not match the validated release template: $unit_name" >&2
      exit 2
    }
  done
fi

if [[ "$mode" == preflight ]]; then
  env_state="not-installed"
  if [[ -f "$environment_file" ]]; then
    env_state="gates-closed"
    if python3 - "$environment_file" <<'PY'
import hashlib
import re
import sys

values = {}
with open(sys.argv[1], encoding="utf-8") as source:
    for raw in source:
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if "=" not in line:
            raise SystemExit(1)
        key, value = line.split("=", 1)
        if key in values:
            raise SystemExit(1)
        values[key] = value
expected = {
    "AIQFOME_NIGHTLY_BRIDGE_URL": "https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/aiqfome-catalog-sync",
    "AIQFOME_NIGHTLY_SOURCE_ACK": "PUBLIC_NIGHTLY_COLLECTION_APPROVED",
    "AIQFOME_NIGHTLY_BRIDGE_ACK": "ADDITIVE_CATALOG_DELIVERY_APPROVED",
    "AIQFOME_NIGHTLY_FULL_SCOPE_ACK": "",
}
ready = all(values.get(key) == value for key, value in expected.items())
secret = values.get("AIQFOME_CATALOG_SYNC_SECRET", "")
ready = ready and bool(re.fullmatch(r"[a-f0-9]{64}", secret))
if ready:
    print("AIQFOME_HOST_SECRET_SHA256=" + hashlib.sha256(secret.encode("utf-8")).hexdigest())
raise SystemExit(0 if ready else 1)
PY
    then
      env_state="canary-ready"
    fi
  fi
  printf 'AIQFOME_HOST_PREFLIGHT=PASS\nRELEASE_SHA=%s\nINSTALL_ROOT=%s\nSERVICE_ACCOUNT=%s\nHOST_ENV=%s\nTIMER_STATE=%s\n' \
    "$actual_sha" "$install_root" "$account_state" "$env_state" "${aiqfome_timer_state:-not-found}"
  exit 0
fi

created_group=false
created_user=false
created_etc_eva=false
created_environment_file=false
created_release_root=false
created_service_unit=false
created_timer_unit=false
apply_complete=false
unit_tmp=""
rollback_apply() {
  local result="$?"
  trap - EXIT
  if [[ -n "$unit_tmp" ]]; then rm -rf "$unit_tmp" || true; fi
  if [[ "$apply_complete" != true && "$result" != 0 ]]; then
    if [[ "$created_timer_unit" == true ]]; then rm -f /etc/systemd/system/eva-aiqfome-nightly.timer || true; fi
    if [[ "$created_service_unit" == true ]]; then rm -f /etc/systemd/system/eva-aiqfome-nightly.service || true; fi
    if [[ "$created_timer_unit" == true || "$created_service_unit" == true ]]; then
      systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    if [[ "$created_environment_file" == true ]]; then rm -f "$environment_file" || true; fi
    if [[ "$created_release_root" == true ]]; then rm -rf "$install_root" || true; fi
    if [[ "$created_user" == true ]]; then userdel eva-aiqfome >/dev/null 2>&1 || true; fi
    if [[ "$created_group" == true ]]; then groupdel eva-aiqfome >/dev/null 2>&1 || true; fi
    if [[ "$created_etc_eva" == true ]]; then rmdir /etc/eva >/dev/null 2>&1 || true; fi
  fi
  exit "$result"
}
trap rollback_apply EXIT

if ! getent group eva-aiqfome >/dev/null; then
  groupadd --system eva-aiqfome
  created_group=true
fi
if ! getent passwd eva-aiqfome >/dev/null; then
  nologin="$(command -v nologin || true)"
  [[ -n "$nologin" ]] || { echo "nologin shell is required" >&2; exit 2; }
  useradd --system --gid eva-aiqfome --home-dir /nonexistent --shell "$nologin" eva-aiqfome
  created_user=true
fi
validate_dedicated_account

[[ -e /etc/eva ]] || created_etc_eva=true
install -d -o root -g root -m 0755 /etc/eva
if [[ ! -f "$environment_file" ]]; then
  install -o root -g eva-aiqfome -m 0640 \
    "$source_root/scripts/aiqfome/nightly.env.example" "$environment_file"
  created_environment_file=true
else
  validate_environment_file
fi
created_release_root=true
install -d -o root -g root -m 0755 "$install_root/scripts/aiqfome"
for filename in nightly-catalog-worker.py nightly-catalog.service.template nightly-catalog.timer.template nightly.env.example nightly-policy.example.json nightly-README.md; do
  install -o root -g root -m 0444 \
    "$source_root/scripts/aiqfome/$filename" \
    "$install_root/scripts/aiqfome/$filename"
done

unit_tmp="$(mktemp -d)"
python3 - "$source_root" "$unit_tmp" "$expected_sha" <<'PY'
from pathlib import Path
import sys

source, output = Path(sys.argv[1]), Path(sys.argv[2])
root = str(Path("/opt/eva-aiqfome/releases") / sys.argv[3])
for template, name in (
    ("nightly-catalog.service.template", "eva-aiqfome-nightly.service"),
    ("nightly-catalog.timer.template", "eva-aiqfome-nightly.timer"),
):
    contents = (source / "scripts/aiqfome" / template).read_text()
    if "@EVA_ROOT@" in contents:
        contents = contents.replace("@EVA_ROOT@", root)
    if "@EVA_ROOT@" in contents:
        raise SystemExit("unresolved EVA_ROOT placeholder")
    (output / name).write_text(contents)
PY
systemd-analyze verify "$unit_tmp/eva-aiqfome-nightly.service" "$unit_tmp/eva-aiqfome-nightly.timer"

install -o root -g root -m 0644 \
  "$unit_tmp/eva-aiqfome-nightly.service" \
  /etc/systemd/system/eva-aiqfome-nightly.service
created_service_unit=true
install -o root -g root -m 0644 \
  "$unit_tmp/eva-aiqfome-nightly.timer" \
  /etc/systemd/system/eva-aiqfome-nightly.timer
created_timer_unit=true
systemctl daemon-reload

timer_state="$(systemctl is-enabled eva-aiqfome-nightly.timer 2>/dev/null || true)"
if [[ "$timer_state" == enabled || "$timer_state" == enabled-runtime ]] || \
  systemctl is-active --quiet eva-aiqfome-nightly.timer || \
  systemctl is-active --quiet eva-aiqfome-nightly.service; then
  echo "unexpected Aiqfome unit activation after installation" >&2
  exit 2
fi
printf 'AIQFOME_HOST_UNITS_INSTALLED=true\nRELEASE_SHA=%s\nTIMER_STATE=%s\nSERVICE_STARTED=false\n' \
  "$actual_sha" "${timer_state:-disabled}"
apply_complete=true
