# bootstrap/argo-cd

Upstream Argo CD **v3.6.4** manifests plus a kustomize **Component** with the generic config:

| Setting | Why |
|---|---|
| `kustomize.buildOptions: --enable-helm --load-restrictor LoadRestrictionsNone` | platform/tenant kustomizations inflate Helm charts and read shared values files outside their root |
| `application.resourceTrackingMethod: annotation` | no label collisions with Helm/Kyverno-generated objects |
| `applicationsetcontroller.policy: create-update` | ApplicationSets never delete Applications on their own (explicit deletion only) |
| `controller.diff.server.side: true` | server-side diff; pairs with `ServerSideApply=true` |
| RBAC `policy.default: role:readonly` | |
| tolerations `CriticalAddonsOnly` | Argo CD runs on the tainted system node group before Karpenter exists |

- `standard/`: single replica of each component (dev / qa / perf)
- `ha/`: upstream HA manifest (prod)

Both apply on a bare cluster (no CRDs other than Argo CD's own):

```bash
kubectl apply --server-side --force-conflicts -k bootstrap/argo-cd/standard
```

After bootstrap the `argocd` Application (prune **disabled**) manages Argo CD from
`clusters/<cluster>/argocd`.
