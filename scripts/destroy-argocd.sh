#!/usr/bin/env bash
# Tear down everything Argo CD created, in dependency order, so that Terraform destroy
# finds no leftover AWS resources (EC2 from Karpenter, EBS volumes, NLB targets):
#
#   workloads -> tenants (vClusters) -> Karpenter nodes -> platform -> Argo CD
#
#   scripts/destroy-argocd.sh <cluster> [--yes]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLUSTER="${1:?usage: $0 <cluster> [--yes]}"
CTX="$(kubectl config current-context)"
[[ "$CTX" == *"$CLUSTER"* ]] || { echo "kubectl context '$CTX' is not $CLUSTER" >&2; exit 1; }
if [[ "${2:-}" != "--yes" ]]; then
  read -r -p "Destroy ALL tenants, platform add-ons and Argo CD on $CLUSTER? type the cluster name: " a
  [[ "$a" == "$CLUSTER" ]] || { echo "aborted"; exit 1; }
fi
VARIANT="$(awk '$1=="variant:"{print $2; exit}' "$ROOT/clusters/$CLUSTER/cluster.yaml")"
k() { kubectl -n argocd "$@"; }

wait_gone() { # <kind> <selector/name args...>
  for _ in $(seq 1 90); do
    [[ -z "$(kubectl get "$@" -o name 2>/dev/null)" ]] && return 0; sleep 10
  done
  echo "timeout waiting for: $*" >&2; return 1
}

echo ">> stop the root app from recreating anything"
k patch application root --type json -p '[{"op":"remove","path":"/spec/syncPolicy/automated"}]' 2>/dev/null || true

delete_layer() { # <appset> <label value>
  echo ">> $1: delete ApplicationSet (orphan) and Applications (cascade)"
  k delete applicationset "$1" --cascade=orphan --ignore-not-found
  k delete applications -l "platform.gitops/layer=$2" --wait=false --ignore-not-found
  wait_gone -n argocd applications -l "platform.gitops/layer=$2" || true
}

delete_layer workloads workloads
delete_layer tenants tenants
echo ">> tenant namespaces"
kubectl delete ns -l platform.gitops/tenant --wait=true --ignore-not-found || true

echo ">> Karpenter nodes (EC2 instances)"
kubectl delete nodepools.karpenter.sh --all --ignore-not-found || true
wait_gone nodeclaims.karpenter.sh || true

echo ">> platform: edge first (TargetGroupBinding needs the LB controller to deregister targets)"
k delete applicationset platform --cascade=orphan --ignore-not-found
for app in envoy-gateway kube-prometheus-stack reloader kyverno-policies external-dns; do
  k delete application "$app" --ignore-not-found --wait=true --timeout=10m || true
done
kubectl delete pvc -A -l app.kubernetes.io/name=prometheus --ignore-not-found || true
for app in kyverno metrics-server cert-manager aws-load-balancer-controller storage-classes karpenter external-secrets; do
  k delete application "$app" --ignore-not-found --wait=true --timeout=10m || true
done

echo ">> Argo CD (argocd and root apps are orphaned: Argo CD itself is removed below)"
for app in root argocd; do
  k patch application "$app" --type json -p '[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
  k delete application "$app" --cascade=orphan --ignore-not-found || true
done
k get applications -o name 2>/dev/null | while read -r a; do
  k patch "$a" --type json -p '[{"op":"remove","path":"/metadata/finalizers"}]' 2>/dev/null || true
done
kubectl delete -k "$ROOT/bootstrap/argo-cd/${VARIANT:-standard}" --ignore-not-found || true
kubectl delete ns argocd --ignore-not-found

echo
echo "Remaining PVs (should be none):"; kubectl get pv 2>/dev/null || true
echo "Now run terraform destroy for the cluster stack (aws-infrastructure-stackholder)."
