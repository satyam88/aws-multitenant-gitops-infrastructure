#!/usr/bin/env bash
# One-time GitHub setup for the GitOps repo (run from the environments checkout):
#   1. creates the PRIVATE repo <owner>/aws-gitops-infrastructure (if missing)
#   2. rewrites the repo owner in both trees if it is not 'satyam88'
#   3. pushes this directory as branch 'environments' (default) and the sibling
#      ../aws-gitops-infrastructure-tenants as branch 'tenants' -> two sibling checkouts
#   4. creates an ed25519 deploy key (read-only) for Argo CD, stores the private key in
#      Secrets Manager common/argocd/gitops-infrastructure-ssh and deletes it locally
#
#   scripts/init-branches.sh <owner> [--with-terraform-repos]
#     --with-terraform-repos  also create/push ../terraform-aws-modules (+ tag v0.1.0) and
#                             ../aws-infrastructure-stackholder as private repos (branch main)
set -euo pipefail

[[ $# -ge 1 ]] || { sed -n '2,13p' "$0"; exit 1; }
OWNER="$1"; WITH_TF="${2:-}"
REPO=aws-gitops-infrastructure
ENV_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PARENT="$(dirname "$ENV_DIR")"
TEN_DIR="$PARENT/${REPO}-tenants"
REGION="${AWS_REGION:-ap-south-1}"
SECRET_ID="common/argocd/gitops-infrastructure-ssh"

[[ -d "$TEN_DIR" ]] || { echo "Missing sibling checkout $TEN_DIR (tenants branch content)" >&2; exit 1; }
gh auth status >/dev/null || { echo "gh is not authenticated" >&2; exit 1; }
gh auth setup-git   # git pushes go over https with the gh token (Argo CD itself pulls over SSH with the deploy key)

rewrite_owner() { # <dir>
  [[ "$OWNER" == "satyam88" ]] && return 0
  grep -rlI --exclude-dir=.git 'satyam88' "$1" | while read -r f; do
    sed -i.bak "s#satyam88/#${OWNER}/#g; s#github.com:satyam88#github.com:${OWNER}#g; s#github_owner = \"satyam88\"#github_owner = \"${OWNER}\"#" "$f" && rm -f "$f.bak"
  done
}

ensure_repo() { # <name>
  if gh repo view "$OWNER/$1" >/dev/null 2>&1; then
    echo ">> $OWNER/$1 exists"
  else
    gh repo create "$OWNER/$1" --private --disable-wiki --description "$2" >/dev/null
    echo ">> created private repo $OWNER/$1"
  fi
}

push_branch() { # <dir> <branch> <remote url>
  local dir="$1" branch="$2" url="$3"
  ( cd "$dir"
    if [[ ! -d .git ]]; then git init -q -b "$branch"; fi
    git checkout -q -B "$branch"
    git remote remove origin 2>/dev/null || true
    git remote add origin "$url"
    git add -A
    git diff --cached --quiet || git commit -q -m "Initial $branch content"
    git push -u origin "$branch"
  )
}

# ---------------------------------------------------------------- GitOps repo
ensure_repo "$REPO" "GitOps for the multi-tenant EKS platform (branches: environments, tenants)"
rewrite_owner "$ENV_DIR"
rewrite_owner "$TEN_DIR"
push_branch "$ENV_DIR" environments "https://github.com/${OWNER}/${REPO}.git"
gh repo edit "$OWNER/$REPO" --default-branch environments >/dev/null
push_branch "$TEN_DIR" tenants "https://github.com/${OWNER}/${REPO}.git"
( cd "$TEN_DIR" && git fetch -q origin environments )   # create-tenant.sh reads origin/environments

# ---------------------------------------------------------------- deploy key -> Secrets Manager
if gh repo deploy-key list -R "$OWNER/$REPO" | grep -q 'argocd'; then
  echo ">> deploy key 'argocd' already present (delete it in GitHub to rotate)"
else
  KEYDIR="$(mktemp -d)"; trap 'rm -rf "$KEYDIR"' EXIT
  ssh-keygen -q -t ed25519 -N '' -C "argocd@${REPO}" -f "$KEYDIR/id"
  gh repo deploy-key add "$KEYDIR/id.pub" -R "$OWNER/$REPO" --title argocd >/dev/null   # read-only
  if aws secretsmanager describe-secret --region "$REGION" --secret-id "$SECRET_ID" >/dev/null 2>&1; then
    aws secretsmanager put-secret-value --region "$REGION" --secret-id "$SECRET_ID" \
      --secret-string "file://$KEYDIR/id" >/dev/null
  else
    aws secretsmanager create-secret --region "$REGION" --name "$SECRET_ID" \
      --description "Argo CD read-only deploy key for ${OWNER}/${REPO}" \
      --secret-string "file://$KEYDIR/id" >/dev/null
  fi
  echo ">> deploy key added (read-only); private key stored in Secrets Manager $SECRET_ID"
fi

# ---------------------------------------------------------------- Terraform repos
if [[ "$WITH_TF" == "--with-terraform-repos" ]]; then
  for r in terraform-aws-modules aws-infrastructure-stackholder; do
    [[ -d "$PARENT/$r" ]] || { echo "skip $r (no $PARENT/$r)"; continue; }
    ensure_repo "$r" "Multi-tenant EKS platform: $r"
    rewrite_owner "$PARENT/$r"
    push_branch "$PARENT/$r" main "https://github.com/${OWNER}/${r}.git"
  done
  ( cd "$PARENT/terraform-aws-modules"
    git rev-parse -q --verify refs/tags/v0.1.0 >/dev/null || git tag v0.1.0
    git push -q origin v0.1.0 )
  echo ">> terraform-aws-modules tagged v0.1.0"
fi

cat <<MSG

Done.
  environments checkout: $ENV_DIR
  tenants checkout:      $TEN_DIR
Next: protect both branches in GitHub (require PR + CI), then follow DEPLOY.md phase 3.
MSG
