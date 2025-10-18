#!/usr/bin/env bash
set -euo pipefail

# Discover all App Runner services ending with -next (or configurable suffix),
# and run k6 against each. Fails (exit 1) if any service breaches thresholds.

if ! command -v aws >/dev/null 2>&1; then
  echo "ERROR: aws CLI not found in PATH" >&2
  exit 2
fi
if ! command -v k6 >/dev/null 2>&1; then
  echo "ERROR: k6 not found in PATH" >&2
  exit 2
fi
if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq not found in PATH" >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
K6_SCRIPT_REL="ci/perf/k6/apprunner-load-test.js"
K6_SCRIPT="$SCRIPT_DIR/k6/apprunner-load-test.js"
: "${SUMMARY_DIR:=/tmp/k6-summaries}"
mkdir -p "$SUMMARY_DIR" || true

: "${AWS_REGION:=${AWS_DEFAULT_REGION:-eu-west-1}}"
: "${SERVICE_SUFFIX:=-next}"

# Optional filters
: "${INCLUDE_SERVICES:=}"        # space-separated names to include
: "${EXCLUDE_SERVICES:=}"        # space-separated names to exclude (exact)
: "${EXCLUDE_PATTERN:=}"         # regex pattern to exclude (substring/regex)
: "${MAX_SERVICES:=0}"           # 0 = no limit
: "${AUTO_TARGET_PATHS:=1}"      # if 1 and TARGET_PATHS not set explicitly, compute per service

# Test profile and thresholds
: "${TARGET_PATHS:=}"
: "${VUS:=10}"
: "${STAGE_PROFILE:=}"           # JSON array; if empty, script defaults apply
: "${THRESHOLD_P95_MS:=500}"
: "${THRESHOLD_ERROR_RATE:=0.01}"
: "${THRESHOLD_CHECKS:=0.99}"
: "${REQUEST_TIMEOUT_MS:=60000}"
: "${DISABLE_STATUS_CHECK:=}"
: "${EXPECTED_STATUS_MIN:=}"
: "${EXPECTED_STATUS_MAX:=}"
: "${DISCOVER_OK_PATHS:=1}"
: "${REQUIRE_OK_PATHS:=}"      # if set, fail when no OK endpoints are found

# Optional headers
: "${TEST_HEADER_NAME:=}"
: "${TEST_HEADER_VALUE:=}"
: "${AUTH_HEADER:=}"
: "${AUTH_MODE:=}"              # 'cookie' to fetch session and set COOKIE header
: "${LOGIN_BASE_URL:=}"         # base URL to login when AUTH_MODE=cookie
: "${LOGIN_PATHS:=}"            # optional JSON array or CSV of login paths
: "${USER_EMAIL:=}"             # username for login
: "${USER_PASS:=}"              # password for login

COOKIE_VAL=""
if [[ "$AUTH_MODE" == "cookie" ]]; then
  if [[ -z "$LOGIN_BASE_URL" ]]; then
    echo "ERROR: LOGIN_BASE_URL is required when AUTH_MODE=cookie" >&2
    exit 2
  fi
  # Avoid echoing credentials
  echo "Obtaining session cookie from $LOGIN_BASE_URL …" >&2
  LOGIN_BASE_URL="$LOGIN_BASE_URL" USER_EMAIL="$USER_EMAIL" USER_PASS="$USER_PASS" LOGIN_PATHS="$LOGIN_PATHS" \
    bash "${SCRIPT_DIR}/get_session_cookie.sh" >/tmp/.k6_cookie 2>/tmp/.k6_cookie.log || {
      echo "ERROR: login failed; see /tmp/.k6_cookie.log" >&2
      exit 1
    }
  COOKIE_VAL=$(cat /tmp/.k6_cookie)
  echo "Got session cookie token (redacted)" >&2
fi

compute_paths_for_service() {
  local name="$1"; local url="$2"
  local ctx="/"
  case "$name" in
    *menu-back-next*) ctx="/menu";;
    *order-back-next*) ctx="/order";;
    *user-back-next*) ctx="/user";;
    *settings-back-next*) ctx="/settings";;
    *payment-back-next*) ctx="/payment";;
    *logistic-back-next*) ctx="/";;
    *notification-back-next*) ctx="/";;
    *voucher-back-next*) ctx="/voucher";;
    *polygon-back-next*) ctx="/polygon";;
  esac
  local paths=()
  if [[ "$ctx" == "/" ]]; then
    paths+=("/v1/healthy")
  else
    paths+=("${ctx}/v1/healthy")
  fi
  paths+=("${ctx}/actuator/health" "/actuator/health" "/status" "${ctx}/status" "/status-public" "${ctx}/health")
  # join by comma
  local IFS=','; echo "${paths[*]}"
}

# If a mapping file exists, prefer its entries for a given service name
paths_from_mapping() {
  local name="$1"
  local mapping_file="$SCRIPT_DIR/service-paths.json"
  if [[ -f "$mapping_file" ]] && jq -e --arg n "$name" 'has($n)' "$mapping_file" >/dev/null 2>&1; then
    jq -r --arg n "$name" '.[$n] | join(",")' "$mapping_file"
  else
    echo ""
  fi
}

discover_ok_paths() {
  local base="$1"; shift
  local cookie="$1"; shift
  local candidates_csv="$1"; shift
  local ok=()
  local IFS=','
  for p in $candidates_csv; do
    p="/${p#/}"
    local code
    if [[ -n "$cookie" ]]; then
      code=$(curl -sS -o /dev/null -w "%{http_code}" -H "Cookie: $cookie" -H 'Accept: application/json, text/plain, */*' "https://${base}${p}" || true)
    else
      code=$(curl -sS -o /dev/null -w "%{http_code}" -H 'Accept: application/json, text/plain, */*' "https://${base}${p}" || true)
    fi
    if [[ "$code" =~ ^2 ]]; then
      ok+=("$p")
    fi
  done
  if ((${#ok[@]} > 0)); then
    local IFS=','; echo "${ok[*]}"
  else
    echo ""
  fi
}

echo "Region: $AWS_REGION" >&2
echo "Suffix filter: *${SERVICE_SUFFIX}" >&2
if [[ -n "$EXCLUDE_PATTERN" ]]; then
  echo "Exclude pattern: $EXCLUDE_PATTERN" >&2
fi

list_json=$(aws apprunner list-services --region "$AWS_REGION" --output json)

if [[ -n "$EXCLUDE_PATTERN" ]]; then
  mapfile -t all_arns < <(jq -r --arg suf "$SERVICE_SUFFIX$" --arg ex "$EXCLUDE_PATTERN" '.ServiceSummaryList[] | select(.ServiceName | test($suf)) | select(.ServiceName | test($ex) | not) | .ServiceArn' <<<"$list_json")
else
  mapfile -t all_arns < <(jq -r --arg suf "$SERVICE_SUFFIX$" '.ServiceSummaryList[] | select(.ServiceName | test($suf)) | .ServiceArn' <<<"$list_json")
fi
echo "Discovered services: ${#all_arns[@]}" >&2

failures=0
tested=0

for arn in "${all_arns[@]}"; do
  svc_json=$(aws apprunner describe-service --region "$AWS_REGION" --service-arn "$arn" --output json)
  name=$(jq -r .Service.ServiceName <<<"$svc_json")
  status=$(jq -r .Service.Status <<<"$svc_json")
  url=$(jq -r .Service.ServiceUrl <<<"$svc_json")

  # Include/exclude filters
  if [[ -n "$INCLUDE_SERVICES" ]]; then
    skip=true
    for inc in $INCLUDE_SERVICES; do
      if [[ "$name" == "$inc" ]]; then skip=false; break; fi
    done
    $skip && { echo "Skip (not included): $name"; continue; }
  fi
  if [[ -n "$EXCLUDE_SERVICES" ]]; then
    for exc in $EXCLUDE_SERVICES; do
      if [[ "$name" == "$exc" ]]; then echo "Skip (excluded): $name"; continue 2; fi
    done
  fi

  if [[ "$status" != "RUNNING" ]]; then
    echo "Skip (status=$status): $name" >&2
    continue
  fi
  if [[ -z "$url" || "$url" == "null" ]]; then
    echo "Skip (no URL): $name" >&2
    continue
  fi

  ((tested++))
  if [[ "$MAX_SERVICES" -gt 0 && "$tested" -gt "$MAX_SERVICES" ]]; then
    echo "Reached MAX_SERVICES=$MAX_SERVICES; stopping discovery loop." >&2
    break
  fi

  echo "\n=== k6: $name ($url) ===" >&2

  # Build env flags for k6
  K6_ENV=(
    -e TARGET_URL="$url"
    -e VUS="$VUS"
    -e THRESHOLD_P95_MS="$THRESHOLD_P95_MS"
    -e THRESHOLD_ERROR_RATE="$THRESHOLD_ERROR_RATE"
    -e THRESHOLD_CHECKS="$THRESHOLD_CHECKS"
    -e REQUEST_TIMEOUT_MS="$REQUEST_TIMEOUT_MS"
  )
  # Per-service paths when AUTO_TARGET_PATHS=1 or TARGET_PATHS empty
  effective_paths="$TARGET_PATHS"
  if [[ -z "$effective_paths" && "$AUTO_TARGET_PATHS" == "1" ]]; then
    # Use mapping file if present, else compute
    effective_paths=$(paths_from_mapping "$name")
    if [[ -z "$effective_paths" ]]; then
      effective_paths=$(compute_paths_for_service "$name" "$url")
    fi
  fi
  # Discover OK paths if requested
  if [[ -n "$effective_paths" && "$DISCOVER_OK_PATHS" == "1" ]]; then
    ok_paths=$(discover_ok_paths "$url" "$COOKIE_VAL" "$effective_paths")
    if [[ -n "$ok_paths" ]]; then
      echo "OK paths: $ok_paths" >&2
      effective_paths="$ok_paths"
      # Enforce status checks for discovered OK endpoints
      K6_ENV+=( -e DISABLE_STATUS_CHECK=0 -e EXPECTED_STATUS_MIN=200 -e EXPECTED_STATUS_MAX=399 )
    else
      if [[ -n "$REQUIRE_OK_PATHS" ]]; then
        echo "No OK endpoints discovered; skipping $name (REQUIRE_OK_PATHS set)" >&2
        continue
      fi
      echo "No 2xx/3xx endpoints discovered; skipping status checks" >&2
      K6_ENV+=( -e DISABLE_STATUS_CHECK=1 )
    fi
  fi
  K6_ENV+=( -e TARGET_PATHS="$effective_paths" )
  if [[ -n "$DISABLE_STATUS_CHECK" ]]; then K6_ENV+=( -e DISABLE_STATUS_CHECK="$DISABLE_STATUS_CHECK" ); fi
  if [[ -n "$EXPECTED_STATUS_MIN" ]]; then K6_ENV+=( -e EXPECTED_STATUS_MIN="$EXPECTED_STATUS_MIN" ); fi
  if [[ -n "$EXPECTED_STATUS_MAX" ]]; then K6_ENV+=( -e EXPECTED_STATUS_MAX="$EXPECTED_STATUS_MAX" ); fi
  if [[ -n "$STAGE_PROFILE" ]]; then K6_ENV+=( -e STAGE_PROFILE="$STAGE_PROFILE" ); fi
  if [[ -n "$TEST_HEADER_NAME" ]]; then K6_ENV+=( -e TEST_HEADER_NAME="$TEST_HEADER_NAME" ); fi
  if [[ -n "$TEST_HEADER_VALUE" ]]; then K6_ENV+=( -e TEST_HEADER_VALUE="$TEST_HEADER_VALUE" ); fi
  if [[ -n "$AUTH_HEADER" ]]; then K6_ENV+=( -e AUTH_HEADER="$AUTH_HEADER" ); fi
  if [[ -n "$COOKIE_VAL" ]]; then K6_ENV+=( -e COOKIE="$COOKIE_VAL" ); fi

  sum_file="$SUMMARY_DIR/${name}.json"
  if ! k6 run "${K6_ENV[@]}" --summary-export "$sum_file" "$K6_SCRIPT"; then
    echo "FAIL: thresholds breached for $name" >&2
    ((failures++))
  else
    echo "PASS: $name" >&2
  fi
done

echo "\nSummary: tested=$tested, failures=$failures" >&2
if [[ "$failures" -gt 0 ]]; then
  exit 1
fi
exit 0
