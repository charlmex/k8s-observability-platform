#!/usr/bin/env bash
# Static checks, run in CI and before pushing:
#   1. kubeconform: every rendered manifest and every manifest in this repo
#      is valid against the Kubernetes and CRD schemas.
#   2. promtool: the alert rules parse and their PromQL is valid.
#   3. The dashboard JSON parses and only uses the provisioned datasources.
#
# Needs: helm, yq, kubectl, kubeconform, promtool, jq
set -euo pipefail
cd "$(dirname "$0")/.."

KUBE_VERSION=${KUBE_VERSION:-1.37.0}
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

scripts/render.sh

echo "==> kubeconform"
# CRD definitions themselves are skipped (they are schemas, not resources).
# Kinds without a published schema are reported in the summary, not failed.
find rendered apps bootstrap manifests -name '*.yaml' \
    -not -name kustomization.yaml -not -name 'kind-config.yaml' -print0 |
  xargs -0 kubeconform \
    -strict -summary -output text \
    -kubernetes-version "$KUBE_VERSION" \
    -schema-location default -schema-location "$CRD_SCHEMAS" \
    -skip CustomResourceDefinition \
    -ignore-missing-schemas

echo "==> promtool check rules"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for f in manifests/prometheusrule-*.yaml; do
  yq '.spec' "$f" > "$tmp/$(basename "$f")"
done
promtool check rules "$tmp"/*.yaml

echo "==> dashboards"
for f in manifests/dashboards/*.json; do
  bad=$(jq -r '[.. | objects | select(has("datasource")) | .datasource | objects | .uid]
               | unique | map(select(. != "prometheus" and . != "loki")) | join(",")' "$f")
  if [[ -n "$bad" ]]; then
    echo "$f uses datasource uid(s) not provisioned by values/kube-prometheus-stack.yaml: $bad"
    exit 1
  fi
  echo "$f: $(jq -r .title "$f"), $(jq '.panels | length' "$f") panels"
done
