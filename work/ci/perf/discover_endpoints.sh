#!/usr/bin/env bash
set -euo pipefail

# Discover idempotent GET endpoints for each service-* directory and
# write a mapping JSON to ci/perf/service-paths.json. We include only
# paths that do not contain path variables (no '{').

ROOT=${1:-.}
OUT="${ROOT}/ci/perf/service-paths.json"

jqbin=${JQBIN:-jq}
tmp=$(mktemp)
echo '{}' > "$tmp"

add_entry(){
  local svc="$1"; shift
  local arr_csv="$1"; shift
  local arr_json
  arr_json=$(printf '%s' "$arr_csv" | ${jqbin} -Rc 'split(",") | map(select(length>0))')
  ${jqbin} --arg s "$svc" --argjson arr "$arr_json" '. + {($s): $arr}' "$tmp" > "$tmp.new"
  mv "$tmp.new" "$tmp"
}

for dir in ${ROOT}/service-*-back-next; do
  [[ -d "$dir" ]] || continue
  svc=$(basename "$dir")
  # Context path
  ctx=$(rg -n "^server\\.servlet\\.context-path=" -S "$dir"/src/main/resources/application.properties 2>/dev/null | awk -F '=' 'NR==1{print $2}' || true)
  [[ -z "$ctx" ]] && ctx='/'
  # Candidate GET paths
  # 1) @GetMapping("/path") or @GetMapping(value = "/path")
  mapfile -t gm < <(rg -No '@GetMapping\((?:value\s*=\s*)?"[^"\)]+"' -S "$dir" 2>/dev/null | sed -E 's/.*@GetMapping\((?:value\s*=\s*)?"([^"]+)".*/\1/')
  # 2) @RequestMapping(value = "/path", method = RequestMethod.GET)
  mapfile -t rm < <(rg -No '@RequestMapping\([^)]*value\s*=\s*"[^"\)]+"[^)]*RequestMethod\.GET' -S "$dir" 2>/dev/null | sed -E 's/.*value\s*=\s*"([^"]+)".*/\1/')
  cand=("/v1/healthy")
  cand+=("${gm[@]}")
  cand+=("${rm[@]}")
  # Normalize and filter
  uniq=()
  for p in "${cand[@]}"; do
    [[ -z "$p" ]] && continue
    [[ "$p" == *"{"* ]] && continue
    # ensure starts with /
    [[ "$p" != /* ]] && p="/$p"
    # prepend context unless p already includes it
    if [[ "$ctx" != "/" && "$p" != "$ctx"* ]]; then
      p="$ctx${p}"
    fi
    uniq+=("$p")
  done
  # de-duplicate and take top 4
  mapfile -t final < <(printf "%s\n" "${uniq[@]}" | awk '!seen[$0]++' | head -n 4 | paste -sd ',')
  add_entry "$svc" "${final[0]:-}"
done

mv "$tmp" "$OUT"
echo "Wrote $OUT"
