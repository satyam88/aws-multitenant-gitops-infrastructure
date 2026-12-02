# Runbook: offboard a tenant

Deletion is always explicit and always in this order: **disable → back up → delete apps → purge**.
Removing files alone never deletes anything (`create-update` + `preserveResourcesOnDeletion`).

1. **Announce** the date to the owner (`owner` in `tenant.yaml`); remove their API clients.
2. **Disable + back up** (in the tenants checkout, kube context on the cluster):
   ```bash
   scripts/delete-tenant.sh eks-dev-aps1-01 team-d disable
   ```
   - sets `enabled: "false"` in `tenant.yaml` and `apps/*/app.yaml`
   - removes automated sync from `tenant-team-d` and `team-d-*` (nothing deleted)
   - writes `backups/team-d-<timestamp>/` (vCluster objects, host objects, Applications)
   - PVC data is **not** copied: snapshot EBS volumes / copy EFS paths if needed

   Commit, PR, merge. Store the backup outside the repo (it is git-ignored).
3. **Purge** after the agreed grace period:
   ```bash
   scripts/delete-tenant.sh eks-dev-aps1-01 team-d purge
   ```
   - deletes `team-d-*` Applications (cascade: apps inside the vCluster)
   - deletes `tenant-team-d` (cascade: vCluster, HTTPRoute, AppProject), namespace `team-d`,
     Argo CD cluster Secret
   - `git rm -r tenants/eks-dev-aps1-01/team-d`

   Commit, PR, merge.
4. Remove the tenant from `tenant_throttling` (stackholder repo) if listed.
5. Verify:
   ```bash
   kubectl get ns team-d                         # NotFound
   kubectl -n argocd get applications -l platform.gitops/tenant=team-d   # none
   kubectl get pv | grep team-d                  # none (gp3/efs reclaimPolicy Delete; vCluster PVC Retain -> delete manually)
   curl -s -o /dev/null -w '%{http_code}\n' https://api.aws.cloudcortex.in/team-d/   # 404
   ```
   The vCluster's own PVC uses `retentionPolicy: Retain`; delete leftover PVs/EBS volumes once the
   backup is confirmed.
