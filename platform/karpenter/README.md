# karpenter

Chart `oci://public.ecr.aws/karpenter/karpenter` **1.15.3** → `kube-system`, on the tainted system
node group. Credentials: EKS Pod Identity (Terraform `karpenter` module), so no annotation.

Cluster overlay: `settings.clusterName`, `settings.interruptionQueue=Karpenter-<cluster>`,
`AWS_REGION`, plus:
- `EC2NodeClass default`: role `KarpenterNode-<cluster>`, AL2023, subnets/SGs by
  `karpenter.sh/discovery=<cluster>`, IMDSv2 required with **hop limit 1**, encrypted gp3 root
- `NodePool general`: the cluster AZs, arm64 + amd64, c/m/r/t gen > 5;
  capacity `spot + on-demand` (non-prod) or `on-demand` only (prod)
