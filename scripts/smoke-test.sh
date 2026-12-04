#!/usr/bin/env bash
# End-to-end checks once every app is Synced and Healthy. Proves the stack
# does its job, not just that the pods are running:
#   - Prometheus loaded this repo's alert rules and scrapes Loki and Alloy
#   - Alloy is shipping pod logs into Loki and Loki answers queries
#   - Grafana has the provisioned dashboard and its Loki datasource works
#
# Needs: kubectl, curl, jq
set -euo pipefail

NS=monitoring
pids=()
cleanup() { kill "${pids[@]}" 2>/dev/null || true; }
trap cleanup EXIT

forward() { # service local-port remote-port
  kubectl -n "$NS" port-forward "svc/$1" "$2:$3" >/dev/null 2>&1 &
  pids+=($!)
}
forward kube-prometheus-stack-prometheus 9090 9090
forward kube-prometheus-stack-grafana 3000 80
forward loki 3100 3100
sleep 5

# retry <description> <command...>: up to ~5 minutes, for things that take a
# scrape interval or two to show up.
retry() {
  local what=$1; shift
  for _ in $(seq 1 30); do
    if "$@"; then echo "ok: $what"; return 0; fi
    sleep 10
  done
  echo "FAILED: $what"; return 1
}

prom_query() { curl -fsS --get http://localhost:9090/api/v1/query --data-urlencode "query=$1"; }

rules_loaded() {
  curl -fsS http://localhost:9090/api/v1/rules |
    jq -e '[.data.groups[].rules[].name] | contains(["LokiDown", "AlloyDown", "PodRestartingOften"])' >/dev/null
}
target_up() { prom_query "up{namespace=\"$NS\", service=\"$1\"} == 1" | jq -e '.data.result | length > 0' >/dev/null; }
logs_in_loki() {
  curl -fsS --get http://localhost:3100/loki/api/v1/query_range \
    --data-urlencode 'query={namespace="monitoring"}' --data-urlencode 'limit=5' --data-urlencode 'since=15m' |
    jq -e '.data.result | length > 0' >/dev/null
}

GRAFANA_USER=$(kubectl -n "$NS" get secret grafana-admin -o jsonpath='{.data.admin-user}' | base64 -d)
GRAFANA_PASS=$(kubectl -n "$NS" get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d)
grafana() { curl -fsS -u "$GRAFANA_USER:$GRAFANA_PASS" "http://localhost:3000$1"; }
dashboard_provisioned() { grafana /api/dashboards/uid/observability-overview | jq -e '.dashboard.panels | length > 0' >/dev/null; }
loki_datasource_ok() { grafana /api/datasources/uid/loki/health | jq -e '.status == "OK"' >/dev/null; }

failed=0
retry "Prometheus loaded the observability-platform alert rules" rules_loaded || failed=1
retry "Prometheus scrapes Loki" target_up loki || failed=1
retry "Prometheus scrapes Alloy" target_up alloy || failed=1
retry "pod logs from the monitoring namespace are queryable in Loki" logs_in_loki || failed=1
retry "Grafana has the provisioned dashboard" dashboard_provisioned || failed=1
retry "Grafana's Loki datasource passes its health check" loki_datasource_ok || failed=1
exit "$failed"
