#!/usr/bin/env bash
set -Eeuo pipefail

eva_root="${EVA_ROOT:-/opt/evadisparador}"
runtime_env="${EVA_FRONTEND_RUNTIME_ENV:-${eva_root}/production/runtime.env}"
scheduler_env="${EVA_SCHEDULER_RUNTIME_ENV:-${eva_root}/production/scheduler.env}"

fail() {
  printf 'LLM_RUNTIME_RETIREMENT:FAILED:%s\n' "$1" >&2
  exit 1
}

[[ -e "$runtime_env" ]] || fail 'RUNTIME_ENV_MISSING'
[[ ! -L "$runtime_env" && -f "$runtime_env" ]] || fail 'RUNTIME_ENV_NOT_REGULAR_FILE'
if [[ -e "$scheduler_env" || -L "$scheduler_env" ]]; then
  [[ ! -L "$scheduler_env" && -f "$scheduler_env" ]] || fail 'SCHEDULER_ENV_NOT_REGULAR_FILE'
fi

declare -a env_files=("$runtime_env")
[[ -e "$scheduler_env" ]] && env_files+=("$scheduler_env")
declare -a staged_files=()
declare -a changed_files=()
declare -a changed_candidates=()

cleanup() {
  local path
  for path in "${staged_files[@]:-}"; do
    [[ -z "$path" ]] || rm -f -- "$path"
  done
}
trap cleanup EXIT

for env_file in "${env_files[@]}"; do
  dir="$(dirname -- "$env_file")"
  base="$(basename -- "$env_file")"
  candidate="$(mktemp "${dir}/.${base}.llm-retirement.XXXXXX")" || fail 'STAGE_CREATE_FAILED'
  staged_files+=("$candidate")

  if awk '
    BEGIN { count = 0; valid = 0 }
    /^EVA_LLM_CHAT_MODE=/ {
      count++
      value = $0
      sub(/^EVA_LLM_CHAT_MODE=/, "", value)
      sub(/\r$/, "", value)
      if (value == "disabled") valid = 1
    }
    END { exit !(count == 1 && valid == 1) }
  ' "$env_file"; then
    rm -f -- "$candidate"
    staged_files[${#staged_files[@]}-1]=""
    continue
  fi

  content="$(mktemp "${dir}/.${base}.llm-content.XXXXXX")" || fail 'STAGE_CREATE_FAILED'
  staged_files+=("$content")
  awk '
    !/^EVA_LLM_CHAT_MODE=/ { print }
    END { print "EVA_LLM_CHAT_MODE=disabled" }
  ' "$env_file" >"$content" || fail 'CONFIG_RENDER_FAILED'

  # cp -p carries the original owner, group, and mode onto the same-directory
  # staging file before its contents are replaced and atomically renamed.
  cp -p -- "$env_file" "$candidate" || fail 'METADATA_PRESERVE_FAILED'
  cat -- "$content" >"$candidate" || fail 'CONFIG_STAGE_WRITE_FAILED'
  rm -f -- "$content"
  staged_files[${#staged_files[@]}-1]=""
  changed_files+=("$env_file")
  changed_candidates+=("$candidate")
done

if ((${#changed_files[@]} == 0)); then
  printf 'LLM_RUNTIME_RETIREMENT:ALREADY_DISABLED\n'
  exit 0
fi

# Backups are unique and private because runtime files can contain credentials.
for env_file in "${changed_files[@]}"; do
  dir="$(dirname -- "$env_file")"
  backup="$(mktemp "${dir}/$(basename -- "$env_file").pre-llm-retirement.XXXXXX")" || fail 'BACKUP_CREATE_FAILED'
  if ! cp -- "$env_file" "$backup" || ! chmod 600 "$backup"; then
    rm -f -- "$backup"
    fail 'BACKUP_CREATE_FAILED'
  fi
done

for index in "${!changed_files[@]}"; do
  env_file="${changed_files[$index]}"
  candidate="${changed_candidates[$index]}"
  [[ -n "$candidate" && -f "$candidate" ]] || fail 'CONFIG_STAGE_MISSING'
  mv -f -- "$candidate" "$env_file" || fail 'ATOMIC_REPLACE_FAILED'
  for staged_index in "${!staged_files[@]}"; do
    [[ "${staged_files[$staged_index]}" != "$candidate" ]] || staged_files[$staged_index]=""
  done
done

printf 'LLM_RUNTIME_RETIREMENT:DISABLED files=%s\n' "${#changed_files[@]}"
