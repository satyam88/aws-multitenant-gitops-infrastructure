#!/usr/bin/env bash
# Create clusters/<cluster>/ from clusters/_template using Terraform hand-off outputs.
#
#   scripts/new-cluster.sh <cluster> --from-terraform <stack dir>   # runs `terraform output -json` there
#   scripts/new-cluster.sh <cluster> --from-json <file>             # same JSON shape (CI / offline)
#   options: --force (overwrite an existing clusters/<cluster>)
#
# The cluster name is parsed as eks-<profile>-<regioncode>-<NN>:
#   profile prod -> Argo CD HA, Kyverno best-practice policies Enforce, on-demand capacity only
#   otherwise    -> Argo CD standard, Audit, spot + on-demand
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
die() { echo "ERROR: $*" >&2; exit 1; }
usage() { sed -n '2,12p' "$0"; exit 1; }

[[ $# -ge 3 ]] || usage
CLUSTER="$1"; shift
SRC_KIND=""; SRC=""; FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-terraform) SRC_KIND=tf;   SRC="$2"; shift 2 ;;
    --from-json)      SRC_KIND=json; SRC="$2"; shift 2 ;;
    --force)          FORCE=1; shift ;;
    *) usage ;;
  esac
done
[[ -n "$SRC_KIND" ]] || usage

[[ "$CLUSTER" =~ ^eks-(dev|qa|perf|prod)-([a-z]+[0-9]+)-([0-9]{2})$ ]] \
  || die "cluster name must be eks-<dev|qa|perf|prod>-<regioncode>-<NN>, got '$CLUSTER'"
PROFILE="${BASH_REMATCH[1]}"
REGION_CODE="${BASH_REMATCH[2]}"

TMP_JSON="$(mktemp)"; trap 'rm -f "$TMP_JSON"' EXIT
case "$SRC_KIND" in
  tf)
    [[ -d "$SRC" ]] || die "no such Terraform stack dir: $SRC"
    STACKHOLDER_ROOT="$(cd "$SRC" && git rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "$STACKHOLDER_ROOT" && -x "$STACKHOLDER_ROOT/scripts/tf.sh" ]]; then
      REL="$(cd "$SRC" && pwd)"; REL="${REL#"$STACKHOLDER_ROOT"/}"
      "$STACKHOLDER_ROOT/scripts/tf.sh" "$REL" output -json > "$TMP_JSON"
    else
      terraform -chdir="$SRC" output -json > "$TMP_JSON"
    fi ;;
  json) cp "$SRC" "$TMP_JSON" ;;
esac

# Read outputs -> shell variables (python3 ships with macOS command line tools).
eval "$(python3 - "$TMP_JSON" <<'PY'
import json, shlex, sys
o = {k: v["value"] for k, v in json.load(open(sys.argv[1])).items()}
need = ["account_id", "region", "cluster_name", "profile", "azs", "vpc_id", "efs_id", "target_group_arn", "domain"]
missing = [k for k in need if k not in o]
if missing:
    print(f'echo "ERROR: missing terraform outputs: {" ".join(missing)}" >&2; exit 1')
    sys.exit(0)
if len(o["azs"]) != 2:
    print('echo "ERROR: the template supports exactly 2 AZs" >&2; exit 1'); sys.exit(0)
for k in need:
    v = o[k]
    if k == "azs":
        print(f"TF_AZ_1={shlex.quote(v[0])}; TF_AZ_2={shlex.quote(v[1])}")
    else:
        print(f"TF_{k.upper()}={shlex.quote(str(v))}")
PY
)"

[[ "$TF_CLUSTER_NAME" == "$CLUSTER" ]] || die "Terraform cluster_name '$TF_CLUSTER_NAME' != '$CLUSTER'"
[[ "$TF_PROFILE" == "$PROFILE" ]]      || die "Terraform profile '$TF_PROFILE' != '$PROFILE' (from name)"
[[ "$TF_ACCOUNT_ID" =~ ^[0-9]{12}$ ]]   || die "bad account_id"

# ap-south-1 -> aps1, us-east-1 -> use1, eu-central-2 -> euc2
EXPECTED_CODE="$(awk -F- '{printf "%s%s%s", $1, substr($2,1,1), $3}' <<<"$TF_REGION")"
[[ "$EXPECTED_CODE" == "$REGION_CODE" ]] || die "region code '$REGION_CODE' does not match region $TF_REGION ($EXPECTED_CODE)"

if [[ "$PROFILE" == "prod" ]]; then
  ARGOCD_VARIANT=ha; POLICY_ACTION=Enforce; CAPACITY_TYPES='["on-demand"]'
else
  ARGOCD_VARIANT=standard; POLICY_ACTION=Audit; CAPACITY_TYPES='["spot", "on-demand"]'
fi

DEST="$ROOT/clusters/$CLUSTER"
if [[ -e "$DEST" ]]; then
  [[ $FORCE -eq 1 ]] || die "$DEST exists (use --force to regenerate)"
  rm -rf "$DEST"
fi
cp -R "$ROOT/clusters/_template" "$DEST"
find "$DEST" -name charts -type d -prune -exec rm -rf {} +

export __CLUSTER_NAME__="$CLUSTER" __PROFILE__="$PROFILE" __REGION__="$TF_REGION" \
       __REGION_CODE__="$REGION_CODE" __AZ_1__="$TF_AZ_1" __AZ_2__="$TF_AZ_2" \
       __ACCOUNT_ID__="$TF_ACCOUNT_ID" __VPC_ID__="$TF_VPC_ID" __EFS_ID__="$TF_EFS_ID" \
       __EDGE_TG_ARN__="$TF_TARGET_GROUP_ARN" __DOMAIN__="$TF_DOMAIN" \
       __ARGOCD_VARIANT__="$ARGOCD_VARIANT" __POLICY_ACTION__="$POLICY_ACTION" \
       __CAPACITY_TYPES__="$CAPACITY_TYPES"

find "$DEST" -type f \( -name '*.yaml' -o -name '*.yml' \) -print0 | while IFS= read -r -d '' f; do
  python3 - "$f" <<'PY'
import os, re, sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"__[A-Z0-9_]+__", lambda m: os.environ.get(m.group(0), m.group(0)), s)
open(p, "w").write(s)
PY
done

LEFT="$(grep -rnoE '__[A-Z0-9_]+__' "$DEST" || true)"
if [[ -n "$LEFT" ]]; then
  echo "$LEFT" >&2
  rm -rf "$DEST"
  die "unfilled placeholders left (see above); $DEST removed"
fi

echo "Created clusters/$CLUSTER (profile=$PROFILE, argocd=$ARGOCD_VARIANT, policies=$POLICY_ACTION, capacity=$CAPACITY_TYPES)"
echo "Next: scripts/render.sh $CLUSTER && git add clusters/$CLUSTER && git commit -m 'Add $CLUSTER' && git push"
