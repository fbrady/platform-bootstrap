#!/usr/bin/env bash
set -euo pipefail

# Summarize key CloudWatch metrics for App Runner services.
# Usage:
#   AWS_REGION=eu-west-1 ./ci/perf/cw-apprunner-report.sh [-s service1 service2 ...] [-d minutes]
# Defaults to all services ending with -next.

REGION=${AWS_REGION:-${AWS_DEFAULT_REGION:-eu-west-1}}
DURATION_MIN=60
SERVICES=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -s|--services) shift; while [[ $# -gt 0 && $1 != -* ]]; do SERVICES+=("$1"); shift; done;;
    -d|--duration) shift; DURATION_MIN=${1:-60}; shift;;
    *) echo "Unknown arg: $1" >&2; exit 2;;
  esac
done

if [[ ${#SERVICES[@]} -eq 0 ]]; then
  mapfile -t SERVICES < <(aws apprunner list-services --region "$REGION" --output json \
    | jq -r '.ServiceSummaryList[] | select(.ServiceName | test("-next$")) | .ServiceName')
fi

END_TS=$(date -u +%s)
START_TS=$(( END_TS - DURATION_MIN*60 ))

echo '{"region":"'$REGION'","duration_min":'$DURATION_MIN',"services":['
first=true
for NAME in "${SERVICES[@]}"; do
  $first || echo ','
  first=false

  # Identify which metrics exist for this service
  METRICS_JSON=$(aws cloudwatch list-metrics --namespace AWS/AppRunner --region "$REGION" \
    --dimensions Name=ServiceName,Value="$NAME" --output json)

  has_metric() { jq -e --arg n "$1" '.Metrics[]? | select(.MetricName==$n) | length>0' >/dev/null 2>&1 <<<"$METRICS_JSON"; }

  # Prepare queries
  Q=()
  add_q(){ local id="$1" m="$2" stat="$3"; Q+=("Id=$id,MetricStat={Metric={Namespace='AWS/AppRunner',MetricName='$m',Dimensions=[{Name='ServiceName',Value='$NAME'}]},Period=60,Stat=$stat}"); }

  has_metric CPUUtilization && add_q cpu CPUUtilization Average
  has_metric MemoryUtilization && add_q mem MemoryUtilization Average
  has_metric ActiveInstances && add_q inst ActiveInstances Average
  has_metric RequestCount && add_q req RequestCount Sum

  # If no known metrics, output empty
  if [[ ${#Q[@]} -eq 0 ]]; then
    echo '{"name":"'$NAME'","metrics":{}}'
    continue
  fi

  # Build get-metric-data request
  # shellcheck disable=SC2046
  OUT=$(aws cloudwatch get-metric-data --region "$REGION" --start-time $(date -u -d @${START_TS} +%Y-%m-%dT%H:%M:%SZ) \
        --end-time $(date -u -d @${END_TS} +%Y-%m-%dT%H:%M:%SZ) \
        --metric-data-queries $(printf '%s ' "${Q[@]}") --scan-by TimestampDescending --output json)

  # Summarize latest datapoint per metric
  cpu=$(jq -r '.MetricDataResults[]? | select(.Id=="cpu") | .Values[0] // empty' <<<"$OUT")
  mem=$(jq -r '.MetricDataResults[]? | select(.Id=="mem") | .Values[0] // empty' <<<"$OUT")
  inst=$(jq -r '.MetricDataResults[]? | select(.Id=="inst") | .Values[0] // empty' <<<"$OUT")
  req=$(jq -r '.MetricDataResults[]? | select(.Id=="req") | (.Values | add) // empty' <<<"$OUT")

  echo '{"name":"'$NAME'","metrics":{' \
       '"cpu_avg":'${cpu:-null}',' \
       '"mem_avg":'${mem:-null}',' \
       '"active_instances":'${inst:-null}',' \
       '"request_count_sum":'${req:-null} \
       '}}'
done
echo ']}'

