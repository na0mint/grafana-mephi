#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
export KUBECONFIG="$root/.lab/kubeconfig"
base=http://127.0.0.1:3000
app=http://127.0.0.1:8080
password=$(kubectl -n monitoring get secret grafana-admin -o 'go-template={{index .data "admin-password" | base64decode}}')
out="$root/.lab/evidence"
mkdir -p "$out"

grafana() {
  curl -fsS --max-time 10 --user "admin:$password" "$@"
}

wait_for() {
  local label=$1 attempt
  shift
  for ((attempt=0; attempt<72; attempt++)); do
    if "$@"; then
      printf '%s %s\n' "$(date -u +%FT%TZ)" "$label"
      return 0
    fi
    sleep 2
  done
  printf 'Timed out waiting for %s\n' "$label" >&2
  return 1
}

source_query() {
  grafana --get "$base/api/datasources/proxy/uid/prometheus/api/v1/query" --data-urlencode "query=$1"
}

rule_state() {
  local expected=$1
  grafana "$base/api/prometheus/grafana/api/v1/rules" > "$out/alert-$expected.json" &&
    jq -e --arg state "$expected" '
      any(.data.groups[]?.rules[]?;
        .name == "JVM Heap Above 80 Percent" and .state == $state and .health == "ok")
    ' "$out/alert-$expected.json" >/dev/null
}

trace_present() {
  grafana "$base/api/datasources/proxy/uid/jaeger/api/traces/$trace" > "$out/trace.json" 2>/dev/null &&
    jq -e --arg id "$trace" '
      any(.data[]?; .traceID == $id and (.spans | length) >= 2
        and any(.processes[]; .serviceName == "jvm-demo"))
    ' "$out/trace.json" >/dev/null
}

log_present() {
  grafana --get "$base/api/datasources/proxy/uid/elasticsearch/jvm-demo-logs/_search" \
    --data-urlencode "q=traceId:$trace" > "$out/log.json" 2>/dev/null &&
    jq -e --arg id "$trace" '
      any(.hits.hits[]?._source; .traceId == $id and (.message | contains("demo.work completed")))
    ' "$out/log.json" >/dev/null
}

capture_heap() {
  source_query '100 * sum by (instance) (jvm_memory_used_bytes{application="jvm-demo",area="heap"}) / sum by (instance) (jvm_memory_max_bytes{application="jvm-demo",area="heap"} > 0)' |
    tee "$out/heap-$1.json" | jq -e --arg stage "$1" '
    .data.result[0].value[1] | tonumber |
    select(if $stage == "firing" then . > 80 else . < 80 end)
  '
}

grafana "$base/api/dashboards/uid/jvm-lab" > "$out/dashboard.json"
jq -e '.dashboard.panels | length == 6' "$out/dashboard.json" >/dev/null
grafana "$base/api/dashboards/uid/micrometer-4701" > "$out/import-4701.json"
jq -e '.dashboard.title == "JVM (Micrometer)"' "$out/import-4701.json" >/dev/null
for datasource in prometheus elasticsearch jaeger; do
  grafana "$base/api/datasources/uid/$datasource" > "$out/datasource-$datasource.json"
done

source_query 'up{job="jvm-demo"}' > "$out/prometheus-up.json"
jq -e 'any(.data.result[]?; .value[1] == "1")' "$out/prometheus-up.json" >/dev/null
for request in {1..30}; do
  curl -fsS --max-time 10 "$app/work" > "$out/request.json"
  sleep 0.1
done
trace=$(jq -er '.traceId | select(test("^[0-9a-f]{32}$"))' "$out/request.json")
wait_for "Jaeger trace $trace" trace_present
printf 'Dashboard with trace: %s/d/jvm-lab/spring-boot-observability?var-traceId=%s\n' "$base" "$trace"
printf 'Imported dashboard: %s/d/micrometer-4701/jvm-micrometer\n' "$base"
printf 'Alert rule: %s/alerting/grafana/jvm-heap-over-80/view\n' "$base"

wait_for "Normal" rule_state inactive
cp "$out/alert-inactive.json" "$out/alert-normal.json"
capture_heap normal
trap 'curl -fsS --max-time 10 -X POST "$app/demo/heap/release" >/dev/null || true' EXIT
curl -fsS --max-time 20 -X POST "$app/demo/heap/fill" | tee "$out/fill.json"
printf '\n'
wait_for "Pending" rule_state pending
wait_for "Alerting" rule_state firing
capture_heap firing
if [[ ${HOLD_ALERT_SECONDS:-0} != 0 ]]; then
  sleep "$HOLD_ALERT_SECONDS"
fi
curl -fsS --max-time 20 -X POST "$app/demo/heap/release" | tee "$out/release.json"
printf '\n'
trap - EXIT
wait_for "Normal after release" rule_state inactive
cp "$out/alert-inactive.json" "$out/alert-recovered.json"
capture_heap recovered

source_query 'process_cpu_usage{application="jvm-demo"}' > "$out/cpu.json"
source_query 'jvm_gc_pause_seconds_count{application="jvm-demo"}' > "$out/gc.json"
jq -e '.data.result | length > 0' "$out/cpu.json" >/dev/null
jq -e 'any(.data.result[]?; (.value[1] | tonumber) > 0)' "$out/gc.json" >/dev/null
wait_for "Elasticsearch log with the same trace ID" log_present
