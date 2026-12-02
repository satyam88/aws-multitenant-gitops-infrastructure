#!/usr/bin/env bash
# Checks the Mac has every tool and credential the deployment needs.
set -uo pipefail
ok=0
need() { # <cmd> <min hint> <brew pkg>
  if command -v "$1" >/dev/null 2>&1; then
    printf '  ok    %-12s %s\n' "$1" "$($1 ${4:---version} 2>&1 | head -1)"
  else
    printf '  MISS  %-12s brew install %s\n' "$1" "$3"; ok=1
  fi
}
echo "Tools"
need terraform ">=1.10" hashicorp/tap/terraform version
need aws       "v2"     awscli --version
need kubectl   "~EKS"   kubectl "version --client"
need kustomize ">=5"    kustomize version
need helm      ">=3.14" helm version
need gh        ""       gh --version
need git       ""       git --version
need python3   ""       python3 --version
need ssh-keygen ""      openssh -V
need yq        "(optional)" yq --version
need yamllint  "(optional)" yamllint --version
need kubeconform "(optional)" kubeconform -v

TFV="$(terraform version -json 2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin)["terraform_version"])' 2>/dev/null || echo 0)"
python3 - "$TFV" <<'PY' || ok=1
import sys
v = tuple(int(x) for x in sys.argv[1].split(".")[:2] if x.isdigit())
if v < (1, 10):
    print(f"  FAIL  terraform {sys.argv[1]} < 1.10 (needed for S3 use_lockfile)"); sys.exit(1)
PY

echo "Credentials"
if aws sts get-caller-identity --output text --query Arn >/dev/null 2>&1; then
  echo "  ok    aws: $(aws sts get-caller-identity --query Arn --output text) region=${AWS_REGION:-$(aws configure get region)}"
else
  echo "  FAIL  aws: no credentials (aws configure / aws sso login)"; ok=1
fi
if gh auth status >/dev/null 2>&1; then
  echo "  ok    gh: $(gh api user --jq .login)"
else
  echo "  FAIL  gh: run 'gh auth login' (scopes: repo, admin:public_key)"; ok=1
fi
[[ "${AWS_REGION:-$(aws configure get region 2>/dev/null)}" == "ap-south-1" ]] || echo "  warn  AWS region is not ap-south-1 (export AWS_REGION=ap-south-1)"

exit $ok
