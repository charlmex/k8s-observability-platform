# Kubernetes Observability Platform

[![validate](https://github.com/charlmex/k8s-observability-platform/actions/workflows/validate.yaml/badge.svg)](https://github.com/charlmex/k8s-observability-platform/actions/workflows/validate.yaml)

**Metrics, logs, alerts and dashboards for a Kubernetes cluster, delivered by ArgoCD and tested on a throwaway cluster before every merge.**

A GitOps-managed Kubernetes observability platform deploying metrics, alerting, dashboards and centralized logging using **Prometheus**, **Grafana**, **Loki**, **Grafana Alloy**, **Helm** and **ArgoCD**.

Everything runs on a local **kind** cluster and is delivered by ArgoCD from this repository. Three commands bring it up: see [Quick Start](#quick-start).

The platform provides:

* One-command local cluster bootstrap
* GitOps delivery with an ArgoCD app of apps
* Metrics collection, alert rules and dashboards provisioned from git
* Centralized log aggregation, wired into Grafana with no manual steps
* Upstream Helm charts at pinned versions, configured only through values files
* No credentials committed to git
* CI that renders, validates, deploys and smoke-tests the whole stack

---

# Architecture Overview

```mermaid
flowchart LR
  repo[(This repo)] -->|root app, tracks main| argocd[ArgoCD]
  argocd -->|wave 0| kps["kube-prometheus-stack<br/>Prometheus, Alertmanager, Grafana,<br/>kube-state-metrics, node-exporter"]
  argocd -->|"wave 1, once wave 0 is Healthy"| w1

  subgraph w1["Wave 1"]
    direction TB
    alloy["Grafana Alloy<br/>1 replica, no hostPath"]
    loki["Loki<br/>monolithic, PVC, 15 day retention"]
    cfg["monitoring-config<br/>alert rules + dashboard"]
  end

  pods([Every pod]) -->|logs via Kubernetes API| alloy
  alloy -->|push| loki
  cfg -->|rules and dashboard| kps
  kps -.->|"Grafana queries logs,<br/>Prometheus scrapes Loki and Alloy"| loki
```

Wave 1 waits for wave 0 to be healthy, because Loki's and Alloy's ServiceMonitors and the PrometheusRule need the CRDs that kube-prometheus-stack installs. ArgoCD does not wait on child Applications by default; `bootstrap/argocd/argocd-cm.yaml` restores that.

---

# Repository Structure

```
k8s-observability-platform
│
├── bootstrap
│   ├── kind-config.yaml             single-node cluster, node image pinned by digest
│   ├── argocd/                      pinned ArgoCD install (kustomize)
│   └── root-app.yaml                app of apps, tracks main
│
├── apps                             one ArgoCD Application per component
│   ├── kube-prometheus-stack.yaml
│   ├── loki.yaml
│   ├── alloy.yaml
│   └── monitoring-config.yaml
│
├── values                           the only chart configuration in the repo
│   ├── kube-prometheus-stack.yaml
│   ├── loki.yaml
│   └── alloy.yaml
│
├── manifests                        resources this repo owns (kustomize)
│   ├── prometheusrule-observability.yaml
│   ├── dashboards/observability-overview.json
│   └── kustomization.yaml
│
├── scripts
│   ├── kind-up.sh                   create cluster, install ArgoCD, sync
│   ├── wait-for-apps.sh             wait for every app to be Synced + Healthy
│   ├── smoke-test.sh                end-to-end checks
│   ├── render.sh                    render every app the way ArgoCD would
│   └── validate.sh                  kubeconform, promtool, dashboard checks
│
└── .github/workflows/validate.yaml
```

---

# Platform Components

## Upstream charts, pinned

| Component | Chart | Version |
| --- | --- | --- |
| kube-prometheus-stack | `prometheus-community/kube-prometheus-stack` | 94.5.0 |
| Loki | `grafana-community/loki` | 21.6.5 |
| Grafana Alloy | `grafana/alloy` | 1.16.0 |
| ArgoCD | `argoproj/argo-cd` install manifest | v3.6.4 |

Each Application uses ArgoCD multi-source: the chart comes from its upstream Helm repository at a pinned version, and the values file comes from this repo (`$values/values/<app>.yaml`). Upgrading is a one-line version bump that CI deploys and tests. Nothing upstream is vendored.

## Metrics and alerting

kube-prometheus-stack runs Prometheus, Alertmanager and Grafana. Prometheus picks up ServiceMonitors and PrometheusRules from every app, not only its own release, so Loki and Alloy are scraped and the rules in `manifests/` are loaded without extra labels.

Custom alerts (`manifests/prometheusrule-observability.yaml`):

| Alert | Why |
| --- | --- |
| `LokiDown`, `AlloyDown` | If the logging pipeline stops, logs are lost silently. Nothing in the default rule set notices. |
| `LokiRequestErrors` | More than 5% of requests to a Loki route return 5xx. |
| `PodRestartingOften` | More than 3 restarts in 15 minutes, with a pointer to the pod's logs in Loki. |
| `ContainerNearMemoryLimit` | Working set above 90% of the memory limit for 10 minutes, before the OOM kill. |

Control-plane scraping (controller manager, scheduler, etcd, kube-proxy) is disabled because on kind those components bind to 127.0.0.1 and their targets would show as permanently down.

## Logging

**Loki** runs as one process (monolithic mode) storing chunks and index on a 10Gi PVC, with 15 day retention enforced by the compactor. That fits a single-node cluster; the next step at scale is SimpleScalable mode with object storage.

**Grafana Alloy** replaces Promtail, which has reached end of life. One replica discovers pods and tails their logs through the Kubernetes API (`loki.source.kubernetes`), so it needs no hostPath mounts or privileged access. Logs carry `namespace`, `pod`, `container`, `app` and `node` labels.

The old `loki-stack` chart is deprecated; the Loki chart now lives in `grafana-community/helm-charts`.

## Dashboards

Grafana is provisioned with a Loki datasource (`uid: loki`) next to Prometheus (`uid: prometheus`), and the chart's sidecar loads every ConfigMap labelled `grafana_dashboard: "1"`.

`manifests/dashboards/observability-overview.json` shows cluster health from Prometheus beside logs from Loki: pods not ready, restarts, firing alerts, log ingestion rate, log volume and error lines by namespace and app, CPU and memory, and a filterable log panel. To add a dashboard, export it from Grafana as JSON, drop it in `manifests/dashboards/` and add it to `manifests/kustomization.yaml`.

## Secrets

No credentials are committed. `scripts/kind-up.sh` creates the `grafana-admin` Secret with a random password before ArgoCD syncs, and Grafana reads it through `admin.existingSecret`.

---

# Prerequisites

* Docker
* kind (v0.33 or newer)
* kubectl
* openssl

Helm is only needed to run `scripts/validate.sh` locally; ArgoCD renders the charts in the cluster.

---

# Quick Start

```bash
scripts/kind-up.sh          # create the cluster, install ArgoCD, sync main
scripts/wait-for-apps.sh    # wait until every app is Synced and Healthy
scripts/smoke-test.sh       # optional: the same end-to-end checks CI runs
```

To deploy a branch or commit instead of main:

```bash
REVISION=my-branch scripts/kind-up.sh
```

Tear down with `kind delete cluster --name observability`.

---

# Access

**Grafana**

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d
```

Open http://localhost:3000, user `admin`. The "Observability platform overview" dashboard and the Loki datasource are already there.

**Prometheus**

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-prometheus 9090
```

**ArgoCD**

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:443
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

Open https://localhost:8080, user `admin`.

---

# Continuous Integration

`.github/workflows/validate.yaml` runs on every push and pull request:

1. **Static checks** (`scripts/validate.sh`): renders every Application exactly as ArgoCD would (upstream chart at the pinned version plus the values file), validates all output against Kubernetes and CRD schemas with kubeconform, checks the alert rules with `promtool`, and verifies dashboards only reference provisioned datasources.
2. **End to end**: creates a kind cluster, installs ArgoCD, syncs `apps/` at the commit under test, waits for every Application to be Synced and Healthy, then runs `scripts/smoke-test.sh`, which checks that:
   * Prometheus loaded the custom alert rules and is scraping Loki and Alloy
   * pod logs are flowing through Alloy into Loki and can be queried
   * Grafana has the provisioned dashboard and its Loki datasource is healthy

---

# Related reading

* [Kubernetes logging with Loki: from Promtail to Alloy](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/observability/kubernetes-logging-loki-promtail-to-alloy.md): why Alloy replaces Promtail here, and when a DaemonSet is the better choice
* [ADR-0001: ArgoCD App-of-Apps](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/architecture/decisions/0001-argocd-app-of-apps.md): the delivery pattern used in `apps/`
* [Grafana and LLMs](https://github.com/charlmex/platform-engineering-handbook/blob/main/docs/observability/grafana-and-llms.md): extending this Grafana with LLM features without leaking data
* [k8s-platform-bootstrap](https://github.com/charlmex/k8s-platform-bootstrap): the same stack as one part of a full platform, with SSO, alert rules for the platform itself and multiple environments

---

# Technologies Used

| Category           | Technology |
| ------------------ | ---------- |
| Container Platform | Kubernetes |
| Local Cluster      | kind       |
| GitOps             | ArgoCD     |
| Package Management | Helm, Kustomize |
| Metrics            | Prometheus, Alertmanager |
| Visualization      | Grafana    |
| Logging            | Loki, Grafana Alloy |
| CI                 | GitHub Actions, kubeconform, promtool |
| Automation         | Bash       |

---

# Engineering Concepts Demonstrated

* GitOps delivery with an app of apps and ordered sync waves
* Consuming upstream Helm charts at pinned versions instead of vendoring them
* Observability of the observability stack (alerts on the logging pipeline itself)
* Dashboards and datasources as code
* Keeping secrets out of git
* Testing infrastructure changes on an ephemeral cluster before merge

---

# Future Improvements

* Alertmanager notification routing (Slack or email) with the receiver secret kept out of git
* Loki in SimpleScalable mode with object storage (S3, or SeaweedFS in-cluster)
* Grafana Alloy as a DaemonSet with clustering for multi-node clusters
* Tracing with Grafana Tempo and OpenTelemetry
* Renovate to open version-bump PRs for the pinned charts
* Ingress for Grafana and Prometheus instead of port-forwarding

---

# Author

Platform Engineering / DevOps portfolio project focused on:

* Kubernetes operations
* GitOps workflows
* Cloud-native observability
* Infrastructure automation
* Secure platform engineering practices
