#!/usr/bin/env bash
# Bootstrap Argo CD on a bare cluster and hand over to GitOps.
#
#   scripts/bootstrap-argocd.sh <cluster>
#
# 1. repo Secret argocd/gitops-infrastructure-repo from Secrets Manager common/argocd/gitops-infrastructure-ssh
# 2. server-side apply bootstrap/argo-cd/<variant from cluster.yaml>
# 3. apply clusters/<cluster>/root (root app, projects, ApplicationSets)
# 4. wait for ESO and ClusterSecretStore platform-common to become Ready
# 5. force-sync argocd (ExternalSecret adopts the repo Secret) and root
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLUSTER="${1:?usage: $0 <cluster>}"
CDIR="$ROOT/clusters/$CLUSTER"
[[ -f "$CDIR/cluster.yaml" ]] || { echo "clusters/$CLUSTER/cluster.yaml not found (run new-cluster.sh)" >&2; exit 1; }

# cluster.yaml keys are unique, so a plain key lookup is enough (no yq/PyYAML needed).
val() { awk -v k="$1:" '$1==k {gsub(/"/,"",$2); print $2; exit}' "$CDIR/cluster.yaml"; }
REGION="$(val region)"
VARIANT="$(val variant)"
REPO_URL="$(grep -m1 -oE 'git@github.com:[^ ]+\.git' "$CDIR/root/root-app.yaml")"
SECRET_ID="common/argocd/gitops-infrastructure-ssh"

CTX="$(kubectl config current-context)"
[[ "$CTX" == *"$CLUSTER"* ]] || {
  echo "kubectl context '$CTX' does not look like $CLUSTER."
  echo "Run: aws eks update-kubeconfig --region $REGION --name $CLUSTER --alias $CLUSTER" >&2; exit 1; }

echo ">> [1/5] repository Secret from Secrets Manager $SECRET_ID"
kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f - >/dev/null
KEY="$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "$SECRET_ID" --query SecretString --output text)"
kubectl -n argocd create secret generic gitops-infrastructure-repo \
  --from-literal=type=git --from-literal=name=aws-gitops-infrastructure \
  --from-literal=url="$REPO_URL" --from-literal=sshPrivateKey="$KEY" \
  --dry-run=client -o yaml \
| kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml \
| kubectl apply -f - >/dev/null
unset KEY

echo ">> [2/5] Argo CD ($VARIANT)"
kubectl apply --server-side --force-conflicts -k "$ROOT/bootstrap/argo-cd/$VARIANT" >/dev/null
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=10m
kubectl -n argocd rollout status deploy/argocd-applicationset-controller --timeout=10m
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=10m

echo ">> [3/5] root (clusters/$CLUSTER/root)"
kubectl apply --server-side --force-conflicts -k "$CDIR/root" >/dev/null

echo ">> [4/5] waiting for External Secrets + ClusterSecretStore platform-common (Karpenter must add nodes first)"
for _ in $(seq 1 120); do
  kubectl get crd clustersecretstores.external-secrets.io >/dev/null 2>&1 && \
  kubectl get clustersecretstore platform-common >/dev/null 2>&1 && break
  sleep 10
done
kubectl wait clustersecretstore/platform-common --for=condition=Ready --timeout=20m

echo ">> [5/5] force-sync argocd and root"
for app in argocd root; do
  kubectl -n argocd annotate application "$app" argocd.argoproj.io/refresh=hard --overwrite >/dev/null
  kubectl -n argocd patch application "$app" --type merge -p \
    '{"operation":{"initiatedBy":{"username":"bootstrap-argocd.sh"},"sync":{"syncOptions":["ServerSideApply=true","SkipDryRunOnMissingResource=true"]}}}' >/dev/null
done
kubectl -n argocd wait externalsecret/gitops-infrastructure-repo --for=condition=Ready --timeout=10m || true

echo
kubectl -n argocd get applications -o custom-columns=NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status
cat <<MSG

Argo CD UI:  kubectl -n argocd port-forward svc/argocd-server 8080:443   -> https://localhost:8080
Password:    kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
MSG
