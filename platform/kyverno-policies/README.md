# kyverno-policies

| Policy | Type | Mode |
|---|---|---|
| `sync-vcluster-secret` | generate | Secret `vc-<t>` in ns `<t>` → Argo CD cluster Secret `argocd/vcluster-<t>`, server `https://<t>.<t>` |
| `pin-tenant-zone` | mutate | pods in namespaces labelled `platform.gitops/zone` get `nodeSelector topology.kubernetes.io/zone` |
| `restrict-host-namespaces` | validate | **Enforce** (excludes `kube-system`, `monitoring`) |
| `disallow-loadbalancer-services` | validate | **Enforce**: the only public entry is API Gateway |
| `disallow-latest-tag` | validate | Audit; **Enforce in prod** |
| `require-requests-limits` | validate | Audit; **Enforce in prod** |

`rbac.yaml` aggregates the extra permissions Kyverno needs (Secrets for generate, Namespaces for
the zone lookup). The prod switch is a patch in `clusters/<cluster>/platform/kyverno-policies`
written by `new-cluster.sh` (`__POLICY_ACTION__`).
