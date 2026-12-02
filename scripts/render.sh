#!/usr/bin/env bash
# Render everything Argo CD would render for a cluster, exactly as Argo CD does it
# (kustomize --enable-helm --load-restrictor LoadRestrictionsNone).
#
#   scripts/render.sh                 # every clusters/* (except _template)
#   scripts/render.sh <cluster>...    # selected clusters
#   scripts/render.sh --bootstrap     # bootstrap/argo-cd/{standard,ha} only
#
# Output: .rendered/<cluster>/<component>.yaml   (git-ignored)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/.rendered"
KOPTS=(--enable-helm --load-restrictor LoadRestrictionsNone)
command -v kustomize >/dev/null || { echo "kustomize is required (brew install kustomize)" >&2; exit 1; }
command -v helm >/dev/null || { echo "helm is required (brew install helm)" >&2; exit 1; }

fail=0
build() { # <dir> <out file>
  mkdir -p "$(dirname "$2")"
  if kustomize build "${KOPTS[@]}" "$1" > "$2" 2> "$2.err"; then
    printf '  ok    %-60s %5s docs\n' "${1#"$ROOT"/}" "$(grep -c '^kind:' "$2" || true)"
    rm -f "$2.err"
  else
    printf '  FAIL  %s\n' "${1#"$ROOT"/}"; sed 's/^/        /' "$2.err" | tail -20; fail=1
  fi
}

if [[ "${1:-}" == "--bootstrap" ]]; then
  for v in standard ha; do build "$ROOT/bootstrap/argo-cd/$v" "$OUT/bootstrap/argo-cd-$v.yaml"; done
  exit $fail
fi

if [[ $# -gt 0 ]]; then CLUSTERS=("$@"); else
  CLUSTERS=(); for d in "$ROOT"/clusters/*/; do n="$(basename "$d")"; [[ "$n" == _* ]] || CLUSTERS+=("$n"); done
fi
[[ ${#CLUSTERS[@]} -gt 0 ]] || { echo "no clusters to render"; exit 0; }

for c in "${CLUSTERS[@]}"; do
  D="$ROOT/clusters/$c"; [[ -d "$D" ]] || { echo "no such cluster $c" >&2; exit 1; }
  echo "== $c"
  build "$D/root"   "$OUT/$c/root.yaml"
  build "$D/argocd" "$OUT/$c/argocd.yaml"
  for a in "$D"/platform/*/; do
    a="${a%/}"
    build "$a" "$OUT/$c/platform/$(basename "$a").yaml"
  done
done

# Kustomize downloads charts next to each overlay; keep the tree clean.
find "$ROOT/clusters" "$ROOT/platform" -name charts -type d -prune -exec rm -rf {} +
exit $fail
