# Architecture

A GitOps-managed, multi-tenant Kubernetes platform on AWS. Each environment gets its own EKS
cluster with its own Argo CD. Every tenant gets its own **vCluster** on the host cluster, pinned
to one availability zone. The only public entry is **API Gateway**.

## Layers

| # | Layer | Tool | Where |
|---|---|---|---|
| 01 | AWS infrastructure: VPC, EKS, managed node group, IAM/OIDC, access entries, Karpenter IAM/SQS, IRSA, EFS, API edge | Terraform | `terraform-aws-modules` (code, tagged) + `aws-infrastructure-stackholder` (one state per stack) |
| 02 | GitOps bootstrap: Argo CD, repo access, root Application, AppProjects, ApplicationSets | kubectl once, then Argo CD | `environments` branch: `bootstrap/`, `clusters/<c>/root`, `clusters/<c>/argocd` |
| 03 | Platform: ESO, AWS LBC, cert-manager, external-dns (off), Envoy Gateway, Karpenter, metrics-server, kube-prometheus-stack, Kyverno + policies, storage classes, reloader | Argo CD | `environments`: `platform/<addon>` (bases) + `clusters/<c>/platform/<addon>` (overlays) |
| 04 | Virtual clusters: namespace, vCluster, quota, LimitRange, PSS, network and storage isolation | Argo CD | `tenants` branch: `tenants/<c>/<t>` |
| 05 | Applications inside each vCluster, per-environment values | Argo CD | `tenants`: `tenants/<c>/<t>/apps/<app>` + `apps/<catalog>/<app>/<profile>` |

Layer 01 and the rest only meet through Terraform **outputs**: `account_id`, `vpc_id`, `efs_id`,
`target_group_arn` (plus region, AZs, profile, domain). `scripts/new-cluster.sh --from-terraform`
writes them into `clusters/<c>/cluster.yaml` and the overlays. IAM role ARNs are never copied:
roles are named `<cluster>-<serviceaccount>` and the overlays build
`arn:aws:iam::<account_id>:role/<cluster>-<sa>`.

## Repositories and branches

```
terraform-aws-modules            (main, tags v0.1.0, ...)     no state
aws-infrastructure-stackholder   (main)                        _global/dns, _global/github-oidc,
                                                               accounts/personal/ap-south-1/eks-dev-aps1-01
aws-gitops-infrastructure
  ├─ environments (default)      bootstrap/  platform/  clusters/  scripts/  docs/
  └─ tenants                     tenants/  apps/  scripts/
```

Two long-lived branches split ownership and rate of change. Platform changes (rare, high
blast radius) are reviewed separately from tenant changes (frequent, small blast radius). Every
cluster's Argo CD reads both branches of the same repo over SSH with one **read-only deploy key**
(stored in Secrets Manager `common/argocd/gitops-infrastructure-ssh`).

## Naming

| Thing | Pattern | Example |
|---|---|---|
| Cluster | `eks-<profile>-<regioncode>-<NN>` | `eks-dev-aps1-01` |
| IRSA role | `<cluster>-<serviceaccount>` | `eks-dev-aps1-01-external-secrets` |
| Karpenter | `KarpenterNode-<cluster>`, `Karpenter-<cluster>` (SQS) | |
| Secrets Manager | `common/…`, `<profile>/…`, `<cluster>/…` | `dev/monitoring/grafana-admin` |
| Tenant namespace = vCluster release | `<tenant>` | `team-a` |
| Argo CD cluster for a tenant | `https://<t>.<t>` | `https://team-a.team-a` |
| Workload Application | `<tenant>-<app>` | `team-a-podinfo` |

## Argo CD objects per cluster (`clusters/<c>/root`)

```
Application root  (self-managing, prune off)
├─ Application argocd            clusters/<c>/argocd       (prune off: never deletes Argo CD)
├─ AppProject platform, tenants
├─ ApplicationSet platform   ── git files clusters/<c>/platform/*/app.yaml   rev environments
│                                 enabled: "true"  → Application <addon>, project platform
├─ ApplicationSet tenants    ── git files tenants/<c>/*/tenant.yaml           rev tenants
│                                 → Application tenant-<t>, ns <t> (managedNamespaceMetadata labels)
└─ ApplicationSet workloads  ── git files tenants/<c>/*/apps/*/app.yaml       rev tenants
                                  → Application <t>-<app>, project tenant-<t>,
                                    destination https://<t>.<t>, multi-source chart + $values
```

All three ApplicationSets: `applicationsSync: create-update`, `preserveResourcesOnDeletion: true`.
All Applications: automated sync, `retry.limit: -1` (retry forever), `ServerSideApply`.
Objects whose CRDs come from another Application carry
`argocd.argoproj.io/sync-options: SkipDryRunOnMissingResource=true`, so the first sync converges
without manual ordering (sync waves on generated Applications are informational).

### How platform add-ons are rendered

```
platform/<addon>/chart/helmchart.yaml     HelmChartInflationGenerator: chart, repo, VERSION, values.yaml
platform/<addon>/values.yaml              shared values
platform/<addon>/manifests/               optional static objects
clusters/<c>/platform/<addon>/
  app.yaml                                name, namespace, wave, enabled
  kustomization.yaml                      generators: [chart or ../../../../platform/<addon>/chart]
                                          resources: cluster objects; patches: IRSA annotations
  chart/kustomization.yaml                (optional) patches valuesInline with cluster values
```

Argo CD runs kustomize with `--enable-helm --load-restrictor LoadRestrictionsNone`. The chart
version lives in exactly one place (the base), and per-cluster Helm values are layered with a
kustomize patch on the generator config.

## Bootstrap sequence

```
terraform apply   ──▶  EKS + tainted system nodes (2 × m7g.large) + IAM + SQS + EFS + edge
bootstrap-argocd  ──▶  repo Secret (from Secrets Manager) → Argo CD (server-side apply) → root
Argo CD           ──▶  karpenter (system nodes) → NodePool → Karpenter nodes
                  ──▶  ESO → platform-common Ready → ExternalSecret adopts repo Secret
                  ──▶  cert-manager → LBC (webhook certs) → Envoy Gateway → TargetGroupBinding
                  ──▶  Kyverno + policies → tenants (vClusters) → Kyverno registers vClusters
                  ──▶  workloads into each vCluster
```

Only Argo CD, Karpenter, Kyverno and the EKS add-ons tolerate `CriticalAddonsOnly`; everything
else waits for Karpenter capacity. Retry-forever makes the order self-healing.

## Tenant model

```
host namespace team-a   labels: platform.gitops/tenant=team-a, zone=ap-south-1a, profile=dev,
                        pod-security.kubernetes.io/enforce=baseline
├─ StatefulSet team-a           vCluster control plane (k8s distro, embedded etcd, PVC gp3)
├─ Service team-a :443          → Argo CD cluster https://team-a.team-a
├─ Secret vc-team-a             kubeconfig → (Kyverno) argocd/vcluster-team-a
├─ ResourceQuota / LimitRange   from _shared + profile
├─ NetworkPolicies              workloads: ingress from own vCluster, Envoy, monitoring only
├─ HTTPRoute team-a             /team-a/* → podinfo-x-podinfo-x-team-a:9898
└─ pods synced from the vCluster, e.g. podinfo-…-x-podinfo-x-team-a
AppProject tenant-team-a        destinations: https://team-a.team-a only
```

Tenants never touch the host API. Inside their vCluster they can create anything their
AppProject allows; synced pods are still subject to host PSS, quota, Kyverno and NetworkPolicy.

## AZ pinning

```
tenant.yaml zone ──▶ tenants ApplicationSet ──▶ namespace label platform.gitops/zone=ap-south-1a
                                             ──▶ Kyverno pin-tenant-zone (mutating, CREATE Pod)
                                                 nodeSelector topology.kubernetes.io/zone=ap-south-1a
                                             ──▶ Karpenter NodePool (both AZs) launches in 1a
                                             ──▶ gp3 WaitForFirstConsumer → EBS volume in 1a
```

`team-a`, `team-b` → `ap-south-1a`; `team-c` → `ap-south-1b`. A pod that already sets a zone
selector keeps it (`+()` add-if-absent anchor). `create-tenant.sh` refuses zones the cluster
does not have.

## Edge

```
https://api.aws.cloudcortex.in/team-a/healthz
  │  Route53 alias (zone aws.cloudcortex.in, delegated from cloudcortex.in by NS)
  ▼
API Gateway HTTP API   custom domain + ACM (DNS-validated), execute-api endpoint disabled,
  │                    access logs, default + per-tenant throttling, optional JWT authorizer
  │  routes ANY /team-a, ANY /team-a/{proxy+}, ANY /{proxy+}
  ▼
VPC link  (SG vpclink → nlb :80)
  ▼
internal NLB TCP:80  (SG nlb → node SG :10080)
  ▼
target group  IP :10080   ◀── TargetGroupBinding envoy-gateway-system/envoy-edge (AWS LBC)
  ▼
Envoy (Gateway edge, listener HTTP:80 = container 10080, Service envoy-edge ClusterIP)
  │  HTTPRoute team-a: PathPrefix /team-a → URLRewrite ReplacePrefixMatch /
  ▼
Service podinfo-x-podinfo-x-team-a:9898 (synced by vCluster) → podinfo pod in ap-south-1a
```

The cluster creates no load balancers: LBC only binds targets, Envoy's Service is ClusterIP,
Kyverno forbids `type: LoadBalancer`, tenant quotas set `services.loadbalancers: 0`.
TLS ends at API Gateway; the hop VPC link → NLB → Envoy stays inside the VPC.

## Security notes

- No secrets or account-specific identities in Git: state bucket, admin ARNs, endpoint CIDRs come
  from the environment / CI variables; Secrets Manager holds keys; ESO reads them through IRSA
  limited to `common/*`, `<profile>/*`, `<cluster>/*`.
- EKS API: private endpoint + public endpoint restricted to given CIDRs; `authentication_mode=API`.
- Nodes: IMDSv2 required, hop limit 1 (pods cannot use node credentials).
- CI: GitHub OIDC; plan role read-only; apply role only from the protected `apply` environment.
