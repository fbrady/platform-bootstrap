#!/usr/bin/env bash
set -euo pipefail

# Get a session cookie (e.g., JSESSIONID) by attempting common login endpoints.
# Inputs (env):
#   LOGIN_BASE_URL   Base URL like https://api-staging.lunch.team (required)
#   USER_EMAIL       Username/email (required)
#   USER_PASS        Password (required)
#   LOGIN_PATHS      JSON array or comma-separated paths (optional)
#   INSECURE         If set to 1, allow insecure TLS
# Output: prints cookie string suitable for a Cookie header, e.g., "JSESSIONID=..."

LOGIN_BASE_URL=${LOGIN_BASE_URL:-}
USER_EMAIL=${USER_EMAIL:-}
USER_PASS=${USER_PASS:-}
RAW_PATHS=${LOGIN_PATHS:-}

if [[ -z "$LOGIN_BASE_URL" || -z "$USER_EMAIL" || -z "$USER_PASS" ]]; then
  echo "ERROR: LOGIN_BASE_URL, USER_EMAIL, and USER_PASS are required" >&2
  exit 2
fi

# normalize base (no trailing slash)
LOGIN_BASE_URL=${LOGIN_BASE_URL%/}

declare -a PATHS
if [[ -n "$RAW_PATHS" ]]; then
  if jq -e . >/dev/null 2>&1 <<<"$RAW_PATHS"; then
    mapfile -t PATHS < <(jq -r '.[]' <<<"$RAW_PATHS")
  else
    IFS=',' read -r -a PATHS <<<"$RAW_PATHS"
  fi
else
  PATHS=("/user/v1/login" "/user/v1/login/pre-login" "/login" "/auth/login" "/session" "/api/login" "/users/login")
fi

CURL=(curl -sS -D - -o /dev/null)
[[ "${INSECURE:-0}" == "1" ]] && CURL+=( -k )

cookie=""
for p in "${PATHS[@]}"; do
  p="/${p#/}"
  url="${LOGIN_BASE_URL}${p}"

  # Try Basic auth header (some services authenticate via Basic only)
  basic=$(printf '%s' "${USER_EMAIL}:${USER_PASS}" | base64 -w0 2>/dev/null || printf '%s' "${USER_EMAIL}:${USER_PASS}" | base64)
  h=$("${CURL[@]}" \
        -H "Authorization: Basic ${basic}" \
        -H 'content-type: application/json' \
        -H 'accept: application/json, text/plain, */*' \
        -H 'X-Requested-By: Browser' \
        -X POST "$url" || true)
  set_cookie=$(printf "%s" "$h" | grep -i '^Set-Cookie:' || true)
  if [[ -n "$set_cookie" ]]; then
    cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | grep -i '^JSESSIONID=' | head -n1 | cut -d';' -f1)
    [[ -z "$cookie" ]] && cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | head -n1 | cut -d';' -f1)
  fi
  [[ -n "$cookie" ]] && { echo "$cookie"; exit 0; }

  # Try JSON body
  h=$("${CURL[@]}" -H 'content-type: application/json' \
        --data "{\"username\":\"${USER_EMAIL}\",\"password\":\"${USER_PASS}\"}" "$url" || true)
  set_cookie=$(printf "%s" "$h" | grep -i '^Set-Cookie:' || true)
  if [[ -n "$set_cookie" ]]; then
    cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | grep -i '^JSESSIONID=' | head -n1 | cut -d';' -f1)
    [[ -z "$cookie" ]] && cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | head -n1 | cut -d';' -f1)
  fi
  [[ -n "$cookie" ]] && { echo "$cookie"; exit 0; }

  # Try JSON with email field
  h=$("${CURL[@]}" -H 'content-type: application/json' \
        --data "{\"email\":\"${USER_EMAIL}\",\"password\":\"${USER_PASS}\"}" "$url" || true)
  set_cookie=$(printf "%s" "$h" | grep -i '^Set-Cookie:' || true)
  if [[ -n "$set_cookie" ]]; then
    cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | grep -i '^JSESSIONID=' | head -n1 | cut -d';' -f1)
    [[ -z "$cookie" ]] && cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | head -n1 | cut -d';' -f1)
  fi
  [[ -n "$cookie" ]] && { echo "$cookie"; exit 0; }

  # Try form-encoded
  h=$("${CURL[@]}" -H 'content-type: application/x-www-form-urlencoded' \
        --data-urlencode "username=${USER_EMAIL}" \
        --data-urlencode "password=${USER_PASS}" "$url" || true)
  set_cookie=$(printf "%s" "$h" | grep -i '^Set-Cookie:' || true)
  if [[ -n "$set_cookie" ]]; then
    cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | grep -i '^JSESSIONID=' | head -n1 | cut -d';' -f1)
    [[ -z "$cookie" ]] && cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | head -n1 | cut -d';' -f1)
  fi
  [[ -n "$cookie" ]] && { echo "$cookie"; exit 0; }

  # Try FORM with email field
  h=$("${CURL[@]}" -H 'content-type: application/x-www-form-urlencoded' \
        --data-urlencode "email=${USER_EMAIL}" \
        --data-urlencode "password=${USER_PASS}" "$url" || true)
  set_cookie=$(printf "%s" "$h" | grep -i '^Set-Cookie:' || true)
  if [[ -n "$set_cookie" ]]; then
    cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | grep -i '^JSESSIONID=' | head -n1 | cut -d';' -f1)
    [[ -z "$cookie" ]] && cookie=$(printf "%s\n" "$set_cookie" | sed -E 's/^Set-Cookie:\s*//I' | head -n1 | cut -d';' -f1)
  fi
  [[ -n "$cookie" ]] && { echo "$cookie"; exit 0; }
done

echo "ERROR: Could not obtain session cookie from $LOGIN_BASE_URL using known paths" >&2
exit 1
