# kube-prometheus-stack

Chart `prometheus-community/kube-prometheus-stack` **94.4.0** → `monitoring`.
EKS control-plane scrapers disabled; Prometheus 7d / 15 GB on gp3 20 Gi; webhook certs from
cert-manager; Grafana admin from ExternalSecret `grafana-admin`
(Secrets Manager `<profile>/monitoring/grafana-admin`). Access via port-forward:

```bash
kubectl -n monitoring port-forward svc/kube-prometheus-stack-grafana 3000:80
```
