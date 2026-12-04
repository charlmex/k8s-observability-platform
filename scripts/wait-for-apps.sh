#!/usr/bin/env bash
# Wait until every ArgoCD Application is Synced and Healthy, or fail with a
# dump of what is not.
set -euo pipefail

TIMEOUT=${TIMEOUT:-900}
EXPECTED=${EXPECTED:-$(ls "$(dirname "$0")"/../apps/*.yaml | wc -l)}
deadline=$(( $(date +%s) + TIMEOUT ))

while true; do
  status=$(kubectl -n argocd get applications \
    -o jsonpath='{range .items[*]}{.metadata.name}{" "}{.status.sync.status}{" "}{.status.health.status}{"\n"}{end}')
  total=$(grep -c . <<<"$status" || true)
  green=$(grep -c ' Synced Healthy$' <<<"$status" || true)
  echo "$(date +%T) $green/$EXPECTED apps Synced+Healthy"

  if (( total >= EXPECTED && green == total )); then
    echo "$status" | column -t
    exit 0
  fi

  if (( $(date +%s) > deadline )); then
    echo "Timed out after ${TIMEOUT}s. Current state:"
    echo "$status" | column -t
    for app in $(awk '$2 != "Synced" || $3 != "Healthy" {print $1}' <<<"$status"); do
      echo "---- $app"
      kubectl -n argocd get application "$app" \
        -o jsonpath='{.status.conditions}{"\n"}{.status.operationState.message}{"\n"}'
      kubectl -n argocd get application "$app" \
        -o jsonpath='{range .status.resources[?(@.health.status!="Healthy")]}{.kind}/{.namespace}/{.name} {.status} {.health.status} {.health.message}{"\n"}{end}'
    done
    echo "---- pods not Running/Completed"
    kubectl get pods -A | grep -vE 'Running|Completed' || true
    exit 1
  fi
  sleep 15
done
