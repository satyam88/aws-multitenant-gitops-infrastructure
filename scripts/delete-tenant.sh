#!/usr/bin/env bash
# Explicit, two-step tenant deletion. Nothing is ever deleted by just removing files:
# the ApplicationSets use create-update + preserveResourcesOnDeletion.
#
#   scripts/delete-tenant.sh <cluster> <tenant> disable
#       1. git: enabled: "false" in tenant.yaml and every apps/*/app.yaml
#       2. cluster: turn off auto-sync on tenant-<t> and its workload Applications
#       3. back up: every object inside the vCluster + host namespace objects -> backups/<t>-<ts>/
#
#   scripts/delete-tenant.sh <cluster> <tenant> purge [--force]
#       requires a disabled tenant and a backup (--force skips the backup check)
#       4. delete workload Applications (cascade: removes apps inside the vCluster)
#       5. delete tenant-<t> (cascade: vCluster, HTTPRoute, AppProject) and namespace <t>
#       6. delete the Argo CD cluster Secret, git rm tenants/<cluster>/<t>
#
# Commit and open a PR after each step (the script prints the commands).
set -euo pipefail
source "$(dirname "$0")/lib.sh"

[[ $# -ge 3 ]] || { sed -n '2,19p' "$0"; exit 1; }
CLUSTER="$1"; TENANT="$2"; MODE="$3"; FORCE="${4:-}"
DIR="$ROOT/tenants/$CLUSTER/$TENANT"
[[ -f "$DIR/tenant.yaml" ]] || die "no tenant $TENANT on $CLUSTER"
CTX="$(kubectl config current-context)"
[[ "$CTX" == *"$CLUSTER"* ]] || die "kubectl context '$CTX' is not $CLUSTER"
k() { kubectl -n argocd "$@"; }
apps_of() { k get applications -l "platform.gitops/layer=workloads,platform.gitops/tenant=$TENANT" -o name 2>/dev/null; }

case "$MODE" in
disable)
  echo ">> git: enabled=false"
  sed -i.bak 's/^enabled: .*/enabled: "false"/' "$DIR/tenant.yaml"
  for f in "$DIR"/apps/*/app.yaml; do [[ -f "$f" ]] && sed -i.bak 's/^enabled: .*/enabled: "false"/' "$f"; done
  find "$DIR" -name '*.bak' -delete

  echo ">> cluster: stop auto-sync (Applications stay, nothing is deleted)"
  for a in "application/tenant-$TENANT" $(apps_of); do
    k patch "$a" --type json -p '[{"op":"remove","path":"/spec/syncPolicy/automated"}]' 2>/dev/null || true
  done

  TS="$(date +%Y%m%d-%H%M%S)"; B="$ROOT/backups/$TENANT-$TS"; mkdir -p "$B"
  echo ">> backup -> ${B#"$ROOT"/}"
  kubectl get ns "$TENANT" -o yaml > "$B/host-namespace.yaml"
  kubectl -n "$TENANT" get all,pvc,configmap,httproute,networkpolicy,resourcequota,limitrange -o yaml > "$B/host-objects.yaml" 2>/dev/null || true
  for a in "tenant-$TENANT" $(apps_of | sed 's#.*/##'); do k get application "$a" -o yaml > "$B/argocd-$a.yaml" 2>/dev/null || true; done

  KCFG="$B/.kubeconfig"
  kubectl -n "$TENANT" get secret "vc-$TENANT" -o jsonpath='{.data.config}' | base64 -d > "$KCFG"
  kubectl -n "$TENANT" port-forward "svc/$TENANT" 18443:443 >/dev/null 2>&1 & PF=$!
  trap 'kill $PF 2>/dev/null || true; rm -f "$KCFG"' EXIT
  sleep 3
  VK=(kubectl --kubeconfig "$KCFG" --server https://127.0.0.1:18443 --tls-server-name "$TENANT.$TENANT")
  KINDS="$("${VK[@]}" api-resources --verbs=list -o name | grep -vE '^(events|events.events.k8s.io|componentstatuses|endpoints|endpointslices.discovery.k8s.io)$' | paste -sd, -)"
  "${VK[@]}" get "$KINDS" -A -o yaml > "$B/vcluster-objects.yaml"
  echo "   $(grep -c '^- apiVersion' "$B/vcluster-objects.yaml" || true) objects from the vCluster"
  echo "   NOTE: PVC data is not copied; snapshot EBS volumes if data must be kept."
  cat <<MSG

Disabled. Commit:
  git switch -c offboard/$CLUSTER/$TENANT && git add tenants/$CLUSTER/$TENANT
  git commit -m "Disable tenant $TENANT on $CLUSTER" && git push -u origin HEAD && gh pr create --base tenants --fill
Keep ${B#"$ROOT"/} somewhere safe (it is git-ignored). Then:  $0 $CLUSTER $TENANT purge
MSG
  ;;

purge)
  grep -q '^enabled: "false"' "$DIR/tenant.yaml" || die "tenant is not disabled; run: $0 $CLUSTER $TENANT disable"
  if [[ "$FORCE" != "--force" ]]; then
    ls -d "$ROOT"/backups/"$TENANT"-* >/dev/null 2>&1 || die "no backup in backups/$TENANT-* (or pass --force)"
  fi
  read -r -p "PURGE tenant $TENANT (vCluster, data, namespace) on $CLUSTER? type the tenant name: " a
  [[ "$a" == "$TENANT" ]] || die "aborted"

  echo ">> delete workload Applications (cascade into the vCluster)"
  for a in $(apps_of); do k delete "$a" --wait=true --timeout=10m || true; done

  echo ">> delete tenant-$TENANT (cascade: vCluster, HTTPRoute, AppProject)"
  k delete application "tenant-$TENANT" --wait=true --timeout=15m --ignore-not-found || true
  kubectl delete ns "$TENANT" --wait=true --timeout=15m --ignore-not-found
  k delete appproject "tenant-$TENANT" --ignore-not-found
  k delete secret "vcluster-$TENANT" --ignore-not-found

  echo ">> git rm tenants/$CLUSTER/$TENANT"
  git -C "$ROOT" rm -rq "tenants/$CLUSTER/$TENANT"
  cat <<MSG

Purged. Commit:
  git commit -m "Purge tenant $TENANT on $CLUSTER" && git push && gh pr create --base tenants --fill
Remove $TENANT from tenant_throttling in aws-infrastructure-stackholder if it was listed.
MSG
  ;;
*) die "mode must be disable or purge" ;;
esac
