# envoy-gateway

Chart `oci://docker.io/envoyproxy/gateway-helm` **1.10.0** → `envoy-gateway-system`
(includes Gateway API CRDs). Base adds GatewayClass `envoy-gateway`.

Cluster overlay (`edge.yaml`):
- `EnvoyProxy edge`: Service **`envoy-edge`, type ClusterIP** (no cloud LB), 2 replicas spread over AZs
- `Gateway edge`: listener `http` HTTP:80, routes allowed **only** from namespaces labelled
  `platform.gitops/tenant`
- `TargetGroupBinding envoy-edge`: Service `envoy-edge:80` → Terraform target group (IP, port 10080)

Envoy Gateway runs privileged listener ports at `port + 10000` in the pod, so `:80` → `:10080`.
