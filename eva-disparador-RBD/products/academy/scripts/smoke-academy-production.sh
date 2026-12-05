#!/usr/bin/env bash
set -euo pipefail

BASE_URL="${ACADEMY_PUBLIC_URL:-https://academy.yattatecnologia.com}"
AUTH_ME_STATUS="$(curl -sS -o /dev/null -w "%{http_code}" "$BASE_URL/api/auth/me")"

curl -fsSI "$BASE_URL/login" >/dev/null

case "$AUTH_ME_STATUS" in
  200|301|302|307|308|401)
    echo "auth/me returned expected status: $AUTH_ME_STATUS"
    ;;
  *)
    echo "auth/me returned unexpected status: $AUTH_ME_STATUS" >&2
    exit 1
    ;;
esac

echo "academy smoke ok: $BASE_URL"
