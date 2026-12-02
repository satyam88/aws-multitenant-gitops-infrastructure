# Runbook: add a cluster (qa, perf, prod, or a second dev)

1. **Terraform stack** (stackholder repo): copy the dev stack, change the name and CIDRs.
   ```bash
   cp -R accounts/personal/ap-south-1/eks-dev-aps1-01 accounts/personal/ap-south-1/eks-prod-aps1-01
   # edit terraform.tfvars: cluster_name, vpc_cidr (non-overlapping), subnets, tenant_throttling
   # edit backend.tf: key = accounts/personal/ap-south-1/eks-prod-aps1-01/terraform.tfstate
   ```
   The profile comes from the name (`prod` → one NAT per AZ). PR → plan comment → merge → apply
   in the `apply` environment (or `scripts/tf.sh <stack> apply` locally).

   > Only one stack can own `api.<zone>`. For a second cluster either give `api-edge` a different
   > `api_subdomain` (e.g. `api-prod`) or use a separate zone per environment.

2. **GitOps cluster folder** (environments checkout):
   ```bash
   scripts/new-cluster.sh eks-prod-aps1-01 \
     --from-terraform ../aws-infrastructure-stackholder/accounts/personal/ap-south-1/eks-prod-aps1-01
   scripts/render.sh eks-prod-aps1-01
   ```
   `new-cluster.sh` parses the name, fills every placeholder and fails on leftovers.
   For `prod`: Argo CD **HA**, Kyverno best-practice policies **Enforce**, Karpenter
   **on-demand only**. Commit, PR into `environments`, merge.

3. **Secrets** in Secrets Manager (same account/region):
   - `common/argocd/gitops-infrastructure-ssh` (exists already, shared)
   - `<profile>/monitoring/grafana-admin` if this is the first cluster of the profile

4. **Bootstrap**:
   ```bash
   aws eks update-kubeconfig --region ap-south-1 --name eks-prod-aps1-01 --alias eks-prod-aps1-01
   scripts/bootstrap-argocd.sh eks-prod-aps1-01
   ```

5. **Tenants**: `create-tenant.sh eks-prod-aps1-01 <t> --zone …` in the tenants branch.

6. **Verify** as in DEPLOY.md phase 8.
