# external-secrets

Chart `external-secrets` **2.15.0** → `external-secrets` (API `external-secrets.io/v1`).

| ClusterSecretStore | Secrets Manager keys | Defined in |
|---|---|---|
| `platform-common` | `common/*` | this base (region patched per cluster) |
| `platform-profile` | `<profile>/*` | cluster overlay |
| `platform-cluster` | `<cluster>/*` | cluster overlay |

All three use the controller's IRSA role `<cluster>-external-secrets`, whose policy only allows
those three prefixes. Known keys:

| Key | Used by |
|---|---|
| `common/argocd/gitops-infrastructure-ssh` | Argo CD repo Secret (bootstrap/argocd-repo-creds) |
| `<profile>/monitoring/grafana-admin` | Grafana admin (`{"admin-user":"admin","admin-password":"..."}`) |
