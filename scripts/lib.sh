# shellcheck shell=bash
# Shared helpers for tenant scripts (sourced).
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
die() { echo "ERROR: $*" >&2; exit 1; }

# Print clusters/<cluster>/cluster.yaml from the environments branch.
#   1. git show origin/environments:clusters/<c>/cluster.yaml (after git fetch)
#   2. $CLUSTER_YAML (explicit file, e.g. in CI or before the cluster is committed)
#   3. sibling checkout ../aws-gitops-infrastructure/clusters/<c>/cluster.yaml
cluster_yaml() {
  local c="$1"
  if [[ -n "${CLUSTER_YAML:-}" ]]; then cat "$CLUSTER_YAML"; return; fi
  git -C "$ROOT" fetch -q origin environments 2>/dev/null || true
  if git -C "$ROOT" show "origin/environments:clusters/$c/cluster.yaml" 2>/dev/null; then return; fi
  local sib="$ROOT/../aws-gitops-infrastructure/clusters/$c/cluster.yaml"
  [[ -f "$sib" ]] && { cat "$sib"; return; }
  die "cluster.yaml for $c not found on origin/environments (or set CLUSTER_YAML=<file>)"
}

# yaml_val <key>  (cluster.yaml keys are unique)
yaml_val() { awk -v k="$1:" '$1==k {gsub(/"/,"",$2); print $2; exit}'; }
# yaml_list <key> -> items of a block list under <key>
yaml_list() { awk -v k="$1:" '$1==k {f=1; next} f && $1=="-" {print $2; next} f {exit}'; }

valid_tenant_name() {
  [[ "$1" =~ ^[a-z]([a-z0-9-]{0,28}[a-z0-9])?$ ]] || die "tenant name must be DNS-1123, <= 30 chars: '$1'"
  case "$1" in
    default|argocd|kyverno|monitoring|karpenter|reloader|cert-manager|external-dns|external-secrets|envoy-gateway-system|kube-*)
      die "'$1' is reserved" ;;
  esac
}

render_template() { # <src dir> <dest dir>  (placeholders from exported __X__ env vars)
  cp -R "$1" "$2"
  find "$2" -type f -print0 | while IFS= read -r -d '' f; do
    python3 - "$f" <<'PY'
import os, re, sys
p = sys.argv[1]; s = open(p).read()
s = re.sub(r"__[A-Z0-9_]+__", lambda m: os.environ.get(m.group(0), m.group(0)), s)
open(p, "w").write(s)
PY
  done
  local left; left="$(grep -rnoE '__[A-Z0-9_]+__' "$2" || true)"
  if [[ -n "$left" ]]; then echo "$left" >&2; rm -rf "$2"; die "unfilled placeholders; $2 removed"; fi
}
