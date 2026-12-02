# Runbook: onboard a tenant

**Inputs:** cluster, tenant name (DNS-1123, ≤ 30 chars), zone (one of the cluster AZs), tier, owner.

1. In the **tenants** checkout:
   ```bash
   cd ../aws-gitops-infrastructure-tenants && git switch tenants && git pull
   scripts/create-tenant.sh eks-dev-aps1-01 team-d --zone ap-south-1b --tier standard --owner team-d
   scripts/render-tenants.sh eks-dev-aps1-01 team-d
   ```
   (Or run the **Tenant create** workflow in GitHub Actions.)
2. Branch, commit, PR into `tenants`, wait for `validate-tenants`, merge.
3. Optional: add per-tenant throttling in `aws-infrastructure-stackholder`
   (`tenant_throttling` in the cluster's `terraform.tfvars`) and merge (CI applies). Without it the
   tenant uses the default route and default throttling.
4. Watch it come up:
   ```bash
   kubectl -n argocd get applications -l platform.gitops/tenant=team-d
   kubectl get ns team-d --show-labels
   kubectl -n team-d get pods -o wide            # NODE column: all in ap-south-1b
   kubectl -n argocd get secret vcluster-team-d   # created by Kyverno
   curl -s https://api.aws.cloudcortex.in/team-d/ | jq .message
   ```
5. Give the tenant access to their vCluster (optional):
   ```bash
   kubectl -n team-d get secret vc-team-d -o jsonpath='{.data.config}' | base64 -d > team-d.kubeconfig
   kubectl -n team-d port-forward svc/team-d 8443:443 &
   kubectl --kubeconfig team-d.kubeconfig --server https://127.0.0.1:8443 --tls-server-name team-d.team-d get ns
   ```

**Troubleshooting**

| Symptom | Check |
|---|---|
| `tenant-team-d` missing | `tenant.yaml` has `enabled: "true"` (quoted), file under `tenants/<cluster>/`; ApplicationSet `tenants` status |
| `team-d-podinfo` Unknown cluster | `kubectl -n team-d get secret vc-team-d`; Kyverno `sync-vcluster-secret` UpdateRequests |
| pods Pending | `kubectl get nodeclaims`; Karpenter logs; zone has capacity |
| 404 from API Gateway | route exists; 404 from Envoy → `kubectl -n team-d get httproute team-d -o yaml` (Accepted/ResolvedRefs) |
| 503 | `kubectl -n envoy-gateway-system get targetgroupbinding`; target health in the console |
