#!/usr/bin/env bash
# Render every Application in apps/ to plain manifests under rendered/, the
# same way ArgoCD would: upstream chart at the pinned version + our values
# file, or the kustomize directory of manifests this repo owns.
#
# Needs: helm, yq (mikefarah v4), kubectl (for kustomize)
set -euo pipefail
cd "$(dirname "$0")/.."

OUT=rendered
KUBE_VERSION=${KUBE_VERSION:-1.37.0}
rm -rf "$OUT" && mkdir -p "$OUT"

for app in apps/*.yaml; do
  name=$(yq '.metadata.name' "$app")
  ns=$(yq '.spec.destination.namespace // "default"' "$app")
  out="$OUT/$name.yaml"

  chart=$(yq '[.spec.sources[] | select(has("chart"))][0].chart // ""' "$app")
  if [[ -n "$chart" ]]; then
    repo=$(yq '[.spec.sources[] | select(has("chart"))][0].repoURL' "$app")
    version=$(yq '[.spec.sources[] | select(has("chart"))][0].targetRevision' "$app")
    release=$(yq "[.spec.sources[] | select(has(\"chart\"))][0].helm.releaseName // \"$name\"" "$app")
    values_args=()
    while IFS= read -r vf; do
      [[ -n "$vf" ]] && values_args+=(--values "${vf#\$values/}")
    done < <(yq '[.spec.sources[] | select(has("chart"))][0].helm.valueFiles[]' "$app")

    echo "==> $app: $chart $version from $repo"
    helm template "$release" "$chart" \
      --repo "$repo" --version "$version" \
      --namespace "$ns" --kube-version "$KUBE_VERSION" \
      --include-crds "${values_args[@]}" > "$out"
  else
    path=$(yq '.spec.source.path' "$app")
    echo "==> $app: kustomize $path"
    kubectl kustomize "$path" > "$out"
  fi
done
