# external-dns

Chart `kubernetes-sigs/external-dns` **1.24.0** → `external-dns`. **Disabled** in every cluster
(`app.yaml: enabled: "false"`): the only public record (`api.<zone>`) belongs to Terraform.
Enable it per cluster if internal records are needed; IRSA (`<cluster>-external-dns`) is
already zone-scoped and the overlay sets `domainFilters`, `txtOwnerId=<cluster>`, `upsert-only`.
