# DEPLOY: from an empty AWS account to three tenants behind API Gateway

Everything runs from a Mac. Copy-paste one phase at a time. Region **ap-south-1**, cluster
**eks-dev-aps1-01**, tenants **team-a / team-b (ap-south-1a)** and **team-c (ap-south-1b)**,
URL **https://api.aws.cloudcortex.in/<tenant>/**.

Expected layout (sibling checkouts):

```
multitenant-platform/
  terraform-aws-modules/
  aws-infrastructure-stackholder/
  aws-gitops-infrastructure/            branch environments (this repo, default branch)
  aws-gitops-infrastructure-tenants/    branch tenants
```

```bash
export AWS_REGION=ap-south-1
export GH_OWNER=satyam88                     # your GitHub user
export CLUSTER=eks-dev-aps1-01
export STACK=accounts/personal/ap-south-1/$CLUSTER
cd ~/Desktop/myclasses/AWS/multitenant-platform   # adjust to where the four folders live
```

---

## Phase 0: tools and preflight

```bash
brew install hashicorp/tap/terraform awscli kubectl kustomize helm gh yq
aws configure            # or: aws sso login --profile <p>; export AWS_PROFILE=<p>
gh auth login -s repo,admin:public_key,workflow
gh auth setup-git        # lets terraform fetch the private modules repo over https
aws-gitops-infrastructure/scripts/preflight.sh
```

## Phase 1: GitHub repos, branches and the Argo CD deploy key

Creates the private repos, pushes `environments` (default) + `tenants`, pushes and tags
`terraform-aws-modules` v0.1.0, pushes `aws-infrastructure-stackholder`, adds a **read-only**
deploy key and stores its private half in Secrets Manager
`common/argocd/gitops-infrastructure-ssh`.

```bash
aws-gitops-infrastructure/scripts/init-branches.sh "$GH_OWNER" --with-terraform-repos
gh repo view "$GH_OWNER/aws-gitops-infrastructure" --json defaultBranchRef -q .defaultBranchRef.name   # environments
```

Recommended in GitHub: branch protection on `environments`, `tenants`, `main` (PR + CI required).

## Phase 2: state bucket, DNS zone, NS delegation, CI roles

```bash
cd aws-infrastructure-stackholder
scripts/bootstrap-state-bucket.sh                 # s3://tfstate-<account>-ap-south-1
scripts/tf.sh _global/dns apply                   # zone aws.cloudcortex.in
scripts/delegate-ns.sh                            # prints 4 NS records
```

Add an **NS** record `aws` → those four name servers in the **cloudcortex.in** zone at its DNS
provider (if `cloudcortex.in` is in Route53 in this account: `scripts/delegate-ns.sh --route53`).

```bash
dig +short NS aws.cloudcortex.in                  # must show the awsdns servers before phase 3 (ACM validation)
scripts/tf.sh _global/github-oidc apply           # plan/apply roles for GitHub Actions
cd ..
```

CI (optional now): in `aws-infrastructure-stackholder` settings add variables `AWS_ACCOUNT_ID`,
`EKS_PUBLIC_ACCESS_CIDRS` (e.g. `["203.0.113.10/32"]`), `CLUSTER_ADMIN_ARNS`
(e.g. `["arn:aws:iam::<acct>:role/<you>"]`), secret `MODULES_READ_TOKEN`, and environment `apply`
(required reviewer, branch `main`).

## Phase 3: cluster (≈ 20 min)

```bash
cd aws-infrastructure-stackholder
export TF_VAR_endpoint_public_access_cidrs="[\"$(curl -s https://checkip.amazonaws.com)/32\"]"
scripts/tf.sh $STACK init
scripts/tf.sh $STACK plan
scripts/tf.sh $STACK apply
scripts/tf.sh $STACK output
aws eks update-kubeconfig --region $AWS_REGION --name $CLUSTER --alias $CLUSTER
kubectl get nodes -L topology.kubernetes.io/zone          # 2 system nodes (tainted), 1a + 1b
cd ..
```

## Phase 4: cluster folder from Terraform outputs

```bash
cd aws-gitops-infrastructure
scripts/new-cluster.sh $CLUSTER --from-terraform ../aws-infrastructure-stackholder/$STACK
scripts/render.sh $CLUSTER                                 # every component must say ok
git add clusters/$CLUSTER && git commit -m "Add $CLUSTER" && git push   # or via PR
cd ..
```

## Phase 5: secrets

The deploy key is in place from phase 1. Grafana admin for the `dev` profile:

```bash
aws secretsmanager create-secret --region $AWS_REGION --name dev/monitoring/grafana-admin \
  --secret-string "{\"admin-user\":\"admin\",\"admin-password\":\"$(openssl rand -base64 24)\"}"
aws secretsmanager list-secrets --region $AWS_REGION --query 'SecretList[].Name'
```

## Phase 6: bootstrap Argo CD (≈ 15 min until everything is green)

```bash
cd aws-gitops-infrastructure
scripts/bootstrap-argocd.sh $CLUSTER
kubectl -n argocd get applications -w                      # Ctrl-C when all Synced/Healthy
```

Expected Applications: `root`, `argocd`, 11 platform add-ons (external-dns stays absent: disabled),
`tenant-team-a|b|c`, `team-a|b|c-podinfo`.

## Phase 7: tenants

`team-a`, `team-b`, `team-c` for `eks-dev-aps1-01` are already on the `tenants` branch, so Argo CD
creates them during phase 6. New tenants: [runbooks/onboard-tenant.md](docs/runbooks/onboard-tenant.md).

## Phase 8: verify

```bash
# platform
kubectl get nodes -L topology.kubernetes.io/zone,karpenter.sh/capacity-type,node.platform.gitops/role
kubectl get clustersecretstore
kubectl -n envoy-gateway-system get gateway,targetgroupbinding,svc envoy-edge
kubectl get clusterpolicy

# per-AZ placement: team-a/team-b on ap-south-1a, team-c on ap-south-1b
for t in team-a team-b team-c; do
  echo "== $t ($(kubectl get ns $t -o jsonpath='{.metadata.labels.platform\.gitops/zone}'))"
  kubectl -n $t get pods -o custom-columns=POD:.metadata.name,NODE:.spec.nodeName,ZONE:.spec.nodeSelector.topology\\.kubernetes\\.io/zone
done

# vClusters registered in Argo CD
kubectl -n argocd get secrets -l argocd.argoproj.io/secret-type=cluster

# edge: each tenant URL
for t in team-a team-b team-c; do
  printf '%-7s ' $t; curl -s https://api.aws.cloudcortex.in/$t/ | jq -c '{hostname, message}'
done
curl -s -o /dev/null -w 'unknown tenant -> %{http_code}\n' https://api.aws.cloudcortex.in/nobody/

# isolation: team-a cannot reach team-c
kubectl -n team-a run nettest --rm -it --restart=Never --image=busybox:1.37 -- \
  wget -qO- -T 3 http://podinfo-x-podinfo-x-team-c.team-c:9898 || echo "blocked (expected)"
```

Argo CD UI: `kubectl -n argocd port-forward svc/argocd-server 8080:443` →
https://localhost:8080, user `admin`, password
`kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d`.

## Phase 9: teardown (in this order)

```bash
cd aws-gitops-infrastructure
scripts/destroy-argocd.sh $CLUSTER          # workloads → tenants → Karpenter nodes → platform → Argo CD
cd ../aws-infrastructure-stackholder
scripts/tf.sh $STACK destroy                # api-edge, efs, irsa, karpenter, eks, vpc
# keep or remove the global stacks:
scripts/tf.sh _global/github-oidc destroy
scripts/tf.sh _global/dns destroy           # remove the NS record at the parent zone first
```

Check for leftovers: `aws ec2 describe-instances --filters Name=tag:karpenter.sh/nodepool,Values=* --query 'Reservations[].Instances[].InstanceId'`,
EBS volumes tagged with the cluster, Secrets Manager secrets (scheduled deletion).

---

## Expected monthly cost (dev, ap-south-1, running 24×7)

| Item | Basis | ≈ USD / month |
|---|---|---|
| EKS control plane | $0.10/h | 73 |
| System node group | 2 × m7g.large on-demand | 115–130 |
| Karpenter nodes | 2–3 small/medium, mostly spot (tenants, monitoring, Envoy) | 40–90 |
| NAT gateway | 1 × $0.056/h + data processing + public IPv4 | 45–60 |
| Internal NLB | $0.0225/h + LCU | 17–20 |
| EBS gp3 | node roots, Prometheus 20 Gi, 3 × vCluster 5 Gi (≈ 200 GB) | 18–22 |
| API Gateway HTTP API | per million requests; lab traffic | < 1 |
| EFS, Route53 zone, Secrets Manager, KMS, CloudWatch logs | small | 5–10 |
| **Total** | | **≈ 315–405** (≈ $0.45–0.55/h) |

Stop paying when idle: phase 9 removes everything except the state bucket (cents).
Prices are on-demand list prices as of 2026; check the AWS Pricing Calculator.

## Versions to verify on first run

| Component | Pinned | Where |
|---|---|---|
| Terraform | >= 1.10 (tested 1.14) | `required_version` |
| AWS provider | ~> 6.0 | `providers.tf` |
| terraform-aws-modules/eks | ~> 21.0 (resolved 21.30.x) | `modules/eks-cluster`, `modules/karpenter` |
| terraform-aws-modules/vpc | ~> 6.0 (6.9.x) | `modules/vpc` |
| terraform-aws-modules/iam | ~> 6.0 (6.12.x) | `modules/irsa-roles` |
| EKS Kubernetes | 1.36 | stack `terraform.tfvars` |
| EKS add-ons | `most_recent = true` | check `aws eks describe-addon-versions` compatibility |
| Argo CD | v3.6.4 | `bootstrap/argo-cd/*/kustomization.yaml` |
| AWS Load Balancer Controller | chart 3.7.0 | `platform/aws-load-balancer-controller` |
| cert-manager | v1.21.3 | `platform/cert-manager` |
| external-dns | chart 1.24.0 | `platform/external-dns` |
| External Secrets | chart 2.15.0 (API v1) | `platform/external-secrets` |
| Envoy Gateway | 1.10.0 | `platform/envoy-gateway` |
| Karpenter | 1.15.3 | `platform/karpenter` |
| metrics-server | chart 3.14.0 | `platform/metrics-server` |
| kube-prometheus-stack | 94.4.0 | `platform/kube-prometheus-stack` |
| Kyverno | chart 3.10.0 (1.20) | `platform/kyverno` |
| Reloader | chart 2.2.21 | `platform/reloader` |
| vCluster | 0.36.4 (0.36.x as specified; 0.38 exists) | `tenants/*/*/vcluster` (tenants branch) |
| podinfo | 6.17.0 | `tenants/*/*/apps/podinfo/app.yaml` |

Behaviours worth confirming on the first run (they depend on the versions above):
1. vCluster Secret `vc-<t>` keys `certificate-authority`, `client-certificate`, `client-key`
   (used by Kyverno `sync-vcluster-secret`).
2. Kyverno `generate` with `stringData` + `synchronize: true` keeps the Argo CD cluster Secret
   in sync without flapping.
3. Envoy Gateway honours `EnvoyProxy.spec.provider.kubernetes.envoyService.name: envoy-edge`
   and container port 10080 for listener 80.
4. AWS LBC `TargetGroupBinding` without `spec.networking` leaves the node security group alone
   (Terraform owns that rule).
5. `al2023@latest` in the EC2NodeClass: pin a dated alias before prod.
