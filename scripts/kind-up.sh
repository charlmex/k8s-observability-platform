#!/usr/bin/env bash
# Bring up the observability stack on a local kind cluster.
#
#   scripts/kind-up.sh                 # create cluster, install ArgoCD, sync main
#   REVISION=<sha> scripts/kind-up.sh  # sync a branch or commit instead (used by CI)
#   SKIP_CLUSTER=1 scripts/kind-up.sh  # reuse an existing cluster/context
#
# Needs: kind, kubectl, docker, openssl
set -euo pipefail
cd "$(dirname "$0")/.."

CLUSTER=observability
REVISION=${REVISION:-}

if [[ -z "${SKIP_CLUSTER:-}" ]]; then
  if ! kind get clusters | grep -qx "$CLUSTER"; then
    kind create cluster --config bootstrap/kind-config.yaml
  fi
  kubectl config use-context "kind-$CLUSTER"
fi

echo "==> Installing ArgoCD"
kubectl apply --server-side --force-conflicts -k bootstrap/argocd
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=5m
kubectl -n argocd rollout status deploy/argocd-server --timeout=5m
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=5m

echo "==> Creating the Grafana admin secret (random password, never in git)"
kubectl create namespace monitoring --dry-run=client -o yaml | kubectl apply -f -
if ! kubectl -n monitoring get secret grafana-admin >/dev/null 2>&1; then
  kubectl -n monitoring create secret generic grafana-admin \
    --from-literal=admin-user=admin \
    --from-literal=admin-password="$(openssl rand -base64 24)"
fi

if [[ -z "$REVISION" ]]; then
  echo "==> Applying the root app (tracks main)"
  kubectl apply -f bootstrap/root-app.yaml
else
  # The root app would sync apps/ from main. To test a branch, apply the
  # child apps directly with every reference to this repo pointed at it.
  echo "==> Applying apps/ at $REVISION"
  for f in apps/*.yaml; do
    echo "---"
    sed "s|targetRevision: main|targetRevision: $REVISION|" "$f"
  done | kubectl apply -f -
fi

cat <<MSG

ArgoCD is syncing. Watch it with:
  kubectl -n argocd get applications -w
  scripts/wait-for-apps.sh

ArgoCD:      kubectl -n argocd port-forward svc/argocd-server 8080:443  ->  https://localhost:8080
             user admin, password: kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
Grafana:     kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80  ->  http://localhost:3000
             user admin, password: kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
Prometheus:  kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090  ->  http://localhost:9090
MSG
