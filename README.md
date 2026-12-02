# aws-gitops-infrastructure — branch `environments` (default)

Everything **inside** the EKS clusters of the multi-tenant platform, managed by Argo CD.
This branch holds layers **02 (GitOps bootstrap)** and **03 (platform)**; the `tenants` branch
holds layers **04 (vClusters)** and **05 (applications)**. Every cluster's Argo CD watches both
branches of this repo.

| | |
|---|---|
| Start here | [DEPLOY.md](DEPLOY.md): copy-paste phases from an empty account to three tenants |
| How it works | [docs/architecture.md](docs/architecture.md) |
| Runbooks | [onboard tenant](docs/runbooks/onboard-tenant.md) · [offboard tenant](docs/runbooks/offboard-tenant.md) · [new cluster](docs/runbooks/new-cluster.md) |

```
bootstrap/
  argo-cd/{standard,ha}/      upstream Argo CD v3.6.4 + component/ (generic config); applies on a bare cluster
  argocd-repo-creds/          ExternalSecret that adopts the bootstrap-created repo Secret
platform/<addon>/             shared bases: chart/helmchart.yaml (version), values.yaml, README.md, manifests/
clusters/
  _template/                  filled by scripts/new-cluster.sh
  <cluster>/                  created from Terraform outputs (not committed until the cluster exists)
    cluster.yaml              profile, region, AZs, account, VPC, EFS, edge target group, domain
    root/                     root app, argocd app, AppProjects, ApplicationSets platform/tenants/workloads
    argocd/                   standard (dev/qa/perf) or ha (prod)
    platform/<addon>/         app.yaml + overlay (IRSA patches, EFS class, Karpenter, ESO stores,
                              ClusterIssuers, Envoy edge Gateway + TargetGroupBinding, policies)
scripts/
  preflight.sh                tools + credentials
  init-branches.sh <owner>    private repo, environments (default) + tenants, deploy key -> Secrets Manager
  new-cluster.sh <c> --from-terraform <stack dir>
  bootstrap-argocd.sh <c>     repo Secret, Argo CD, root, wait for ESO, force-sync
  destroy-argocd.sh <c>       workloads -> tenants -> Karpenter nodes -> platform -> Argo CD
  render.sh [<c>|--bootstrap] kustomize --enable-helm exactly like Argo CD
```

## Platform add-ons

| Add-on | Version | Namespace | Notes |
|---|---|---|---|
| external-secrets | 2.15.0 | external-secrets | stores `platform-common` / `-profile` / `-cluster` |
| cert-manager | v1.21.3 | cert-manager | Route53 DNS-01 ClusterIssuers |
| karpenter | 1.15.3 | kube-system | EC2NodeClass (IMDSv2, hop 1) + NodePool over the cluster AZs |
| storage-classes | – | – | `gp3` (default), `efs-sc` |
| metrics-server | 3.14.0 | kube-system | |
| aws-load-balancer-controller | 3.7.0 | kube-system | TargetGroupBinding only |
| kyverno | 3.10.0 | kyverno | |
| kyverno-policies | – | kyverno | vCluster → Argo CD, AZ pinning, guardrails |
| envoy-gateway | 1.10.0 | envoy-gateway-system | Gateway `edge`, Service `envoy-edge` (ClusterIP) |
| external-dns | 1.24.0 | external-dns | **disabled** |
| reloader | 2.2.21 | reloader | |
| kube-prometheus-stack | 94.4.0 | monitoring | |

Enable or disable an add-on per cluster with `enabled: "true"|"false"` in
`clusters/<c>/platform/<addon>/app.yaml`. Disabling stops management but deletes nothing.

## Rules

- No secrets, account-specific identities or state in Git: values come from Terraform outputs
  (`cluster.yaml`), Secrets Manager (via ESO) and the environment.
- Every Application retries forever; objects needing another app's CRDs carry
  `SkipDryRunOnMissingResource=true`.
- The cluster creates no load balancers. The only public entry is API Gateway → VPC link →
  internal NLB → Envoy.

## CI

`validate.yml` on PRs into `environments`: yamllint, shell syntax, generate an example dev **and**
prod cluster from `scripts/fixtures/example-terraform-outputs.json`, render everything (kustomize +
helm), kubeconform with the CRD catalog, secret scan. Renovate (`renovate.json`) opens update PRs
for charts, Argo CD and tenant app charts on **both** branches.
