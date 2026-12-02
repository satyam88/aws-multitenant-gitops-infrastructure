# cert-manager

Chart `jetstack/cert-manager` **v1.21.3** → `cert-manager` (CRDs from the chart, kept on uninstall).

Cluster overlay: IRSA (`<cluster>-cert-manager`, Route53 limited to the platform zone) and
ClusterIssuers `letsencrypt-staging` / `letsencrypt` (ACME DNS-01 via Route53, ambient credentials).
Public TLS for `api.<zone>` is ACM on API Gateway; cert-manager issues in-cluster certificates
(webhooks of LBC and prometheus-operator, and any internal TLS).
