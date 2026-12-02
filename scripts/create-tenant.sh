#!/usr/bin/env bash
# Scaffold a tenant on the tenants branch.
#
#   scripts/create-tenant.sh <cluster> <tenant> --zone <az> [--tier standard|premium] [--owner <who>] [--no-app]
#
# Cluster facts come from `git show origin/environments:clusters/<cluster>/cluster.yaml`;
# the zone must be one of the cluster's AZs. Creates tenants/<cluster>/<tenant>/ with:
#   tenant.yaml, kustomization.yaml, project.yaml, vcluster/, ingress/httproute.yaml, apps/podinfo/
set -euo pipefail
source "$(dirname "$0")/lib.sh"

usage() { sed -n '2,9p' "$0"; exit 1; }
[[ $# -ge 2 ]] || usage
CLUSTER="$1"; TENANT="$2"; shift 2
ZONE=""; TIER=standard; OWNER=""; APP=1
while [[ $# -gt 0 ]]; do
  case "$1" in
    --zone)  ZONE="$2"; shift 2 ;;
    --tier)  TIER="$2"; shift 2 ;;
    --owner) OWNER="$2"; shift 2 ;;
    --no-app) APP=0; shift ;;
    *) usage ;;
  esac
done
[[ -n "$ZONE" ]] || die "--zone is required"
[[ "$TIER" =~ ^(standard|premium)$ ]] || die "--tier must be standard or premium"
valid_tenant_name "$TENANT"
OWNER="${OWNER:-$TENANT}"

CY="$(cluster_yaml "$CLUSTER")"
PROFILE="$(yaml_val profile <<<"$CY")"
AZS="$(yaml_list azs <<<"$CY")"
[[ -n "$PROFILE" ]] || die "no profile in cluster.yaml"
grep -qx "$ZONE" <<<"$AZS" || die "zone '$ZONE' is not one of $CLUSTER's AZs: $(echo $AZS)"
[[ -f "$ROOT/tenants/_shared/profiles/$PROFILE.yaml" ]] || die "no tenants/_shared/profiles/$PROFILE.yaml"

DEST="$ROOT/tenants/$CLUSTER/$TENANT"
[[ ! -e "$DEST" ]] || die "$DEST already exists"
mkdir -p "$ROOT/tenants/$CLUSTER"

export __TENANT__="$TENANT" __CLUSTER__="$CLUSTER" __PROFILE__="$PROFILE" \
       __ZONE__="$ZONE" __TIER__="$TIER" __OWNER__="$OWNER"
render_template "$ROOT/tenants/_template" "$DEST"
[[ $APP -eq 1 ]] || rm -rf "$DEST/apps"

echo "Created tenants/$CLUSTER/$TENANT (profile=$PROFILE zone=$ZONE tier=$TIER owner=$OWNER)"
cat <<MSG
Next:
  scripts/render-tenants.sh $CLUSTER $TENANT
  git switch -c tenant/$CLUSTER/$TENANT && git add tenants/$CLUSTER/$TENANT
  git commit -m "Onboard tenant $TENANT on $CLUSTER" && git push -u origin HEAD
  gh pr create --base tenants --fill
Optional: per-tenant API throttling -> tenant_throttling in aws-infrastructure-stackholder.
URL after sync: $(yaml_val apiUrl <<<"$CY")/$TENANT/
MSG
