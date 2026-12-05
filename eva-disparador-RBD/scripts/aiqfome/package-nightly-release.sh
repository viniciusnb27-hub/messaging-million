#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: package-nightly-release.sh --repo-root PATH --sha FULL_GIT_SHA --output PATH

Builds a host-install package from a clean immutable Git commit. It does not
access the network, configure secrets, install units, or start a worker.
EOF
}

repo_root=""
release_sha=""
output=""
while (($#)); do
  case "$1" in
    --repo-root) repo_root="${2:-}"; shift ;;
    --sha) release_sha="${2:-}"; shift ;;
    --output) output="${2:-}"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if [[ -z "$repo_root" || -z "$release_sha" || -z "$output" ]]; then
  usage >&2
  exit 2
fi
if [[ ! "$release_sha" =~ ^[0-9a-f]{40}$ ]]; then
  echo "sha must be a full lowercase Git SHA" >&2
  exit 2
fi
for command_name in git sha256sum tar gzip realpath; do
  command -v "$command_name" >/dev/null || { echo "required command missing: $command_name" >&2; exit 2; }
done
repo_root="$(realpath -e "$repo_root")"
output_parent="$(realpath -e "$(dirname "$output")")"
output="$output_parent/$(basename "$output")"
[[ ! -L "$output" ]] || { echo "output must not be a symlink" >&2; exit 2; }
case "$output" in
  "$repo_root"/*) echo "output must be outside the repository" >&2; exit 2 ;;
esac
if [[ "$(git -C "$repo_root" rev-parse --verify HEAD)" != "$release_sha" ]]; then
  echo "repository HEAD does not match requested SHA" >&2
  exit 2
fi
if [[ -n "$(git -C "$repo_root" status --porcelain --untracked-files=all)" ]]; then
  echo "repository must be clean before packaging" >&2
  exit 2
fi
package_files=(
  scripts/aiqfome/nightly-catalog-worker.py
  scripts/aiqfome/nightly-catalog.service.template
  scripts/aiqfome/nightly-catalog.timer.template
  scripts/aiqfome/nightly-host-setup.sh
  scripts/aiqfome/nightly.env.example
  scripts/aiqfome/nightly-policy.example.json
  scripts/aiqfome/nightly-README.md
)
for package_file in "${package_files[@]}"; do
  [[ -f "$repo_root/$package_file" ]] || { echo "release file missing: $package_file" >&2; exit 2; }
done

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
for package_file in "${package_files[@]}"; do
  mkdir -p "$stage/$(dirname "$package_file")"
  cp -p "$repo_root/$package_file" "$stage/$package_file"
done
printf '%s\n' "$release_sha" > "$stage/AIQFOME_RELEASE_SHA"
(
  cd "$stage"
  sha256sum "${package_files[@]}" > SHA256SUMS
  sha256sum --status --check SHA256SUMS
  tar --sort=name --mtime='@0' --owner=0 --group=0 --numeric-owner \
    -cf "$stage/release.tar" AIQFOME_RELEASE_SHA SHA256SUMS "${package_files[@]}"
)
gzip -n -c "$stage/release.tar" > "$output"
chmod 0644 "$output"
printf 'AIQFOME_PACKAGE=%s\nRELEASE_SHA=%s\n' "$output" "$release_sha"
