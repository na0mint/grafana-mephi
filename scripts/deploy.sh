#!/usr/bin/env bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
cluster=jvm-observability
ns=monitoring
context_file="$root/.lab/kubeconfig"
mode=${1:-kind}
chart=14.7.1

for tool in docker kubectl helm jq openssl; do
  command -v "$tool" >/dev/null || { echo "Missing command: $tool" >&2; exit 1; }
done
docker info --format '{{.ServerVersion}}' >/dev/null
mkdir -p .lab

case $mode in
  kind)
    export KUBECONFIG="$context_file"
    if ! kind get clusters | awk -v name="$cluster" '$0 == name {seen=1} END {exit !seen}'; then
      kind create cluster --name "$cluster" --wait 180s --kubeconfig "$KUBECONFIG"
    fi
    kind export kubeconfig --name "$cluster" --kubeconfig "$KUBECONFIG"
    ;;
  --killercoda)
    test -s /etc/killercoda/host
    test "$(kubectl get nodes -o name | wc -l)" -eq 1
    # The disposable playground has a small disk and preloads package archives.
    if command -v apt-get >/dev/null; then
      apt-get clean
    fi
    (umask 077; kubectl config view --raw --minify --flatten > "$context_file")
    export KUBECONFIG="$context_file"
    ;;
  *)
    echo "Usage: $0 [--killercoda]" >&2
    exit 2
    ;;
esac

kubectl wait --for=condition=Ready node --all --timeout=180s
kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f -

docker build -t jvm-demo:1.0.0 app
if [[ $mode == kind ]]; then
  kind load docker-image jvm-demo:1.0.0 --name "$cluster"
else
  docker save jvm-demo:1.0.0 | ctr -n k8s.io images import -
fi
kubectl -n "$ns" apply -f k8s/telemetry.yaml

if ! kubectl -n "$ns" get secret grafana-admin >/dev/null 2>&1; then
  openssl rand -hex 18 | tr -d '\n' |
    kubectl -n "$ns" create secret generic grafana-admin \
      --from-literal=admin-user=admin --from-file=admin-password=/dev/stdin
fi

if [[ ! -s grafana/4701-rev10.json ]]; then
  curl -fsS --retry 3 https://grafana.com/api/dashboards/4701/revisions/10/download \
    -o grafana/4701-rev10.json
fi
jq -e '
  select(.gnetId == 4701 and .title == "JVM (Micrometer)")
  | walk(if . == "${DS_PROMETHEUS}" then "Prometheus" else . end)
  | del(.__inputs) | .id = null | .uid = "micrometer-4701"
' grafana/4701-rev10.json > .lab/4701-import.json

grafana_values=(-f grafana/values.yaml)
if [[ $mode == --killercoda ]]; then
  kubectl apply -f k8s/killercoda-volume.yaml
  public_url=$(sed 's/PORT/3000/g' /etc/killercoda/host)
  grafana_values+=(--set-string "persistence.storageClassName=jvm-lab-local")
  grafana_values+=(--set-string "grafana\\.ini.server.root_url=$public_url")
fi

helm upgrade --install grafana grafana \
  --repo https://grafana-community.github.io/helm-charts --version "$chart" \
  --namespace "$ns" --wait --timeout 12m \
  "${grafana_values[@]}" \
  --set-file dashboards.default.jvm-lab.json=grafana/jvm-lab.json \
  --set-file dashboards.default.jvm-4701.json=.lab/4701-import.json

if [[ $mode == --killercoda ]]; then
  # Let Kibana finish its saved object migrations before starting the JVM.
  kubectl -n "$ns" rollout status deployment/kibana --timeout=8m
fi
kubectl -n "$ns" apply -f k8s/app.yaml

for deployment in prometheus elasticsearch kibana jaeger jvm-demo grafana; do
  kubectl -n "$ns" rollout status "deployment/$deployment" --timeout=6m
done
helm -n "$ns" list
kubectl -n "$ns" get pods,svc,pvc
