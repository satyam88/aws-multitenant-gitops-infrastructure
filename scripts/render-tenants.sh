#!/usr/bin/env bash
# Render tenants as Argo CD would: the tenant kustomization (vCluster chart + HTTPRoute +
# AppProject) and every app chart with its layered values.
#
#   scripts/render-tenants.sh                    # all clusters, all tenants
#   scripts/render-tenants.sh <cluster> [tenant]
#
# Profile for apps/<catalog>/<app>/<profile>/values.yaml comes from tenant.yaml.
# Output: .rendered/<cluster>/<tenant>/{tenant.yaml,apps/<app>.yaml}
set -euo pipefail
source "$(dirname "$0")/lib.sh"
OUT="$ROOT/.rendered"; fail=0

ok()   { printf '  ok    %-55s %5s docs\n' "$1" "$(grep -c '^kind:' "$2" || true)"; }
bad()  { printf '  FAIL  %s\n' "$1"; sed 's/^/        /' "$2" | tail -20; fail=1; }

render_tenant() { # <cluster> <tenant>
  local c="$1" t="$2" d="$ROOT/tenants/$1/$2" o="$OUT/$1/$2"
  mkdir -p "$o/apps"
  # tenant.yaml sanity
  local name profile zone
  name="$(yaml_val name < "$d/tenant.yaml")"; profile="$(yaml_val profile < "$d/tenant.yaml")"; zone="$(yaml_val zone < "$d/tenant.yaml")"
  [[ "$name" == "$t" ]] || { echo "  FAIL  $c/$t: tenant.yaml name '$name' != directory"; fail=1; }
  [[ -n "$zone" ]] || { echo "  FAIL  $c/$t: no zone"; fail=1; }
  if kustomize build --enable-helm --load-restrictor LoadRestrictionsNone "$d" > "$o/tenant.yaml" 2> "$o/err"; then
    ok "tenants/$c/$t" "$o/tenant.yaml"
  else bad "tenants/$c/$t" "$o/err"; fi
  for a in "$d"/apps/*/app.yaml; do
    [[ -f "$a" ]] || continue
    local ad app catalog repo chart ver
    ad="$(dirname "$a")"; app="$(yaml_val name < "$a")"; catalog="$(yaml_val catalog < "$a")"
    repo="$(yaml_val repoURL < "$a")"; chart="$(awk '$1=="chart:"{f=1;next} f&&$1=="name:"{print $2;exit}' "$a")"; ver="$(yaml_val version < "$a")"
    local vf=()
    [[ -f "$ROOT/apps/$catalog/$app/$profile/values.yaml" ]] && vf+=(-f "$ROOT/apps/$catalog/$app/$profile/values.yaml")
    [[ -f "$ad/values.yaml" ]] && vf+=(-f "$ad/values.yaml")
    if helm template "$app" "$chart" --repo "$repo" --version "$ver" -n "$(yaml_val namespace < "$a")" "${vf[@]}" > "$o/apps/$app.yaml" 2> "$o/err"; then
      ok "  app $app ($chart $ver, $profile)" "$o/apps/$app.yaml"
    else bad "  app $app" "$o/err"; fi
  done
  rm -f "$o/err"
}

if [[ $# -ge 1 ]]; then CLUSTERS=("$1"); else
  CLUSTERS=(); for d in "$ROOT"/tenants/*/; do n="$(basename "$d")"; [[ "$n" == _* ]] || CLUSTERS+=("$n"); done
fi
for c in "${CLUSTERS[@]}"; do
  echo "== $c"
  if [[ $# -ge 2 ]]; then render_tenant "$c" "$2"; else
    for t in "$ROOT"/tenants/"$c"/*/; do render_tenant "$c" "$(basename "$t")"; done
  fi
done
find "$ROOT/tenants" -name charts -type d -prune -exec rm -rf {} +
exit $fail
