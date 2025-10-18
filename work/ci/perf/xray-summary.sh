#!/usr/bin/env bash
set -euo pipefail

# Fetch X-Ray service graph and trace summaries for a recent window.
# Usage: AWS_REGION=eu-west-1 ./ci/perf/xray-summary.sh [minutes]

REGION=${AWS_REGION:-${AWS_DEFAULT_REGION:-eu-west-1}}
WIN_MIN=${1:-30}

OUT_DIR=${XRAY_OUT_DIR:-/tmp/xray}
mkdir -p "$OUT_DIR"

end_epoch=$(date -u +%s)
start_epoch=$(( end_epoch - WIN_MIN*60 ))
end_ts=$(date -u -d @${end_epoch} +%Y-%m-%dT%H:%M:%SZ)
start_ts=$(date -u -d @${start_epoch} +%Y-%m-%dT%H:%M:%SZ)

ok() { echo "[ok] $*" >&2; }
warn() { echo "[warn] $*" >&2; }

# Service Graph
if aws xray get-service-graph --region "$REGION" --start-time "$start_ts" --end-time "$end_ts" --output json >"$OUT_DIR/graph.json" 2>"$OUT_DIR/graph.err"; then
  ok "Saved service graph to $OUT_DIR/graph.json"
else
  warn "get-service-graph failed; see $OUT_DIR/graph.err"
fi

# Trace summaries (no sampling for a short window)
if aws xray get-trace-summaries --region "$REGION" --start-time "$start_ts" --end-time "$end_ts" --no-sampling --output json >"$OUT_DIR/summaries.json" 2>"$OUT_DIR/summaries.err"; then
  ok "Saved trace summaries to $OUT_DIR/summaries.json"
  # Collect up to 25 trace IDs to fetch details
  ids=$(jq -r '.TraceSummaries[]?.Id' "$OUT_DIR/summaries.json" | head -n 25 | paste -sd ' ' -)
  if [[ -n "$ids" ]]; then
    if aws xray batch-get-traces --region "$REGION" --trace-ids $ids --output json >"$OUT_DIR/traces.json" 2>"$OUT_DIR/traces.err"; then
      ok "Saved trace details to $OUT_DIR/traces.json"
    else
      warn "batch-get-traces failed; see $OUT_DIR/traces.err"
    fi
  else
    warn "No trace IDs found in summaries"
  fi
else
  warn "get-trace-summaries failed; see $OUT_DIR/summaries.err"
fi

# Simple summary
{
  echo "Window (min): $WIN_MIN"
  echo "Graph nodes: $(jq -r '.Services | length' "$OUT_DIR/graph.json" 2>/dev/null || echo 0)"
  echo "Trace count: $(jq -r '.TraceSummaries | length' "$OUT_DIR/summaries.json" 2>/dev/null || echo 0)"
} >"$OUT_DIR/summary.txt" || true
ok "Wrote summary $OUT_DIR/summary.txt"

echo "$OUT_DIR"
