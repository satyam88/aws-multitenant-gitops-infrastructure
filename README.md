# aws-gitops-infrastructure — branch `tenants`

Layers **04 (virtual clusters)** and **05 (applications)** of the multi-tenant EKS platform.
Platform engineers own this branch; every change goes through a PR. The `environments` branch
(default) holds Argo CD bootstrap, platform add-ons and the per-cluster ApplicationSets that read
this branch.

```
tenants/
  _shared/
    vcluster/values.yaml          vCluster 0.36.x: embedded etcd, quota, LimitRange, NetworkPolicy, fromHost storageClasses
    profiles/{dev,qa,perf,prod}.yaml
  _template/                      used by scripts/create-tenant.sh
  eks-dev-aps1-01/
    team-a/  (ap-south-1a)
    team-b/  (ap-south-1a)
    team-c/  (ap-south-1b)
      tenant.yaml                 name, profile, zone, tier, owner, enabled  -> tenants ApplicationSet
      kustomization.yaml          project + vcluster + ingress
      project.yaml                AppProject tenant-<t>: destination only https://<t>.<t>
      vcluster/                   Helm vcluster 0.36.4, release = namespace = <t>
      ingress/httproute.yaml      /<t>/* -> rewrite / -> podinfo-x-podinfo-x-<t>:9898
      apps/podinfo/{app.yaml,values.yaml}  -> workloads ApplicationSet -> Application <t>-podinfo
apps/
  saas/podinfo/{dev,qa,perf,prod}/values.yaml
scripts/
  create-tenant.sh  delete-tenant.sh  render-tenants.sh  lib.sh
```

## What Argo CD does with it

| ApplicationSet (environments branch) | Reads | Creates |
|---|---|---|
| `tenants` | `tenants/<cluster>/*/tenant.yaml` (`enabled: "true"`) | `tenant-<t>` → namespace `<t>` labelled `platform.gitops/{tenant,zone,profile}` + PSS baseline, vCluster, HTTPRoute, AppProject |
| `workloads` | `tenants/<cluster>/*/apps/*/app.yaml` | `<t>-<app>` → chart into vCluster `https://<t>.<t>` with `$values/apps/<catalog>/<app>/<profile>/values.yaml` + tenant `values.yaml` |

Both use `applicationsSync: create-update` and `preserveResourcesOnDeletion`, so removing or
disabling files never deletes anything. Deletion is explicit (below).

How the pieces connect:
1. vCluster writes its kubeconfig to Secret `vc-<t>` (server `https://<t>.<t>`).
2. Kyverno `sync-vcluster-secret` copies it into Argo CD as cluster `https://<t>.<t>`.
3. Kyverno `pin-tenant-zone` adds `nodeSelector topology.kubernetes.io/zone=<zone>` to every pod
   in namespace `<t>` (vCluster control plane and synced workloads), and Karpenter adds capacity there.
4. The HTTPRoute attaches to Gateway `envoy-gateway-system/edge`; API Gateway forwards
   `https://api.aws.cloudcortex.in/<t>/...` to it.

## Onboard

```bash
scripts/create-tenant.sh eks-dev-aps1-01 team-d --zone ap-south-1b --owner team-d
scripts/render-tenants.sh eks-dev-aps1-01 team-d
git switch -c tenant/eks-dev-aps1-01/team-d && git add tenants && git commit -m "Onboard team-d" && git push -u origin HEAD
gh pr create --base tenants --fill
```

…or run the **Tenant create** workflow (Actions tab), which opens the same PR.

## Offboard (always explicit)

```bash
scripts/delete-tenant.sh eks-dev-aps1-01 team-d disable   # enabled=false, auto-sync off, backup -> backups/
# PR + merge the disable commit
scripts/delete-tenant.sh eks-dev-aps1-01 team-d purge     # delete apps -> vCluster/namespace -> git rm
# PR + merge the purge commit
```

## Isolation per tenant

| Concern | Mechanism |
|---|---|
| API / control plane | own vCluster (embedded etcd), own AppProject limited to `https://<t>.<t>` |
| Compute | ResourceQuota + LimitRange (profile-sized), PSS **baseline** on the host namespace |
| Network | vCluster NetworkPolicies: workloads accept traffic only from their own vCluster, Envoy, monitoring; no egress to private ranges or IMDS |
| Storage | host StorageClasses synced read-only (`gp3`, `efs-sc`); PVCs land in the tenant's AZ |
| Placement | namespace label `platform.gitops/zone` + Kyverno → nodeSelector on every pod |
| Exposure | only via HTTPRoute on the shared edge Gateway; `LoadBalancer` Services forbidden |

## CI

- `validate-tenants` (`.github/workflows/validate-tenants.yml`): yamllint, tenant facts against `origin/environments:clusters/<c>/cluster.yaml`,
  render (kustomize + helm), kubeconform with the CRD catalog.
- `Tenant create`: workflow_dispatch → `create-tenant.sh` → PR into `tenants`.
- Renovate (config on the default branch) also targets this branch.
