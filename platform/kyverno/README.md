# kyverno

Chart `kyverno/kyverno` **3.10.0** (Kyverno 1.20) → `kyverno`. Controllers tolerate
`CriticalAddonsOnly` so admission keeps working while Karpenter replaces nodes.
Webhooks skip `kube-system`, `kyverno`, `argocd`. Policies live in `../kyverno-policies`.
