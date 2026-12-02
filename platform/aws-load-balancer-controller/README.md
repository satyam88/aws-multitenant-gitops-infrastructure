# aws-load-balancer-controller

Chart `eks-charts/aws-load-balancer-controller` **3.7.0** → `kube-system`.

Used **only** for the `TargetGroupBinding` that registers Envoy pod IPs in the Terraform-owned
target group. The controller never creates load balancers: no IngressClass, no service mutator
webhook, and Kyverno forbids `Service type=LoadBalancer`.

Cluster overlay sets `clusterName`, `region`, `vpcId` (pods cannot use IMDS, hop limit 1) and the
IRSA annotation `arn:aws:iam::<account>:role/<cluster>-aws-load-balancer-controller`.
Webhook certificates come from cert-manager (`enableCertManager: true`).
