# apps/

Per-profile Helm values for applications deployed **into** tenant vClusters by the workloads
ApplicationSet.

```
apps/<catalog>/<app>/<profile>/values.yaml     catalog: infra | saas | tenant
```

The workloads ApplicationSet passes, in order:
1. `apps/<catalog>/<app>/<profile>/values.yaml` (profile from the cluster: dev, qa, perf, prod)
2. `tenants/<cluster>/<tenant>/apps/<app>/values.yaml` (tenant overrides)

Missing files are ignored (`ignoreMissingValueFiles: true`).
