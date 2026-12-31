{{- /*
Two Applications for each tenant of this installation (docs/adr/0014). The documents come from its configuration repo:
deploy-argo-cd.sh checks them and puts them into the values of the root Application. Without them, nothing is rendered.
  tenant-<name>-base      before every product: namespaces, limits, the tenant's account
  tenant-<name>-delivery  after every product: its rights there, its project, and the ApplicationSet of its units
A tenant whose document is gone stays as it is, with its rights and its data. The two never count as unhealthy for the
root Application (bootstrap/values.yaml), so no tenant can hold up the platform.
  include "tenants" (dict "root" $ "products" <names of the products that are deployed>)
*/ -}}
{{- define "tenants" -}}
{{- $root := .root }}
{{- $products := .products }}
{{- range $tenant := $root.Values.tenants }}
{{- range $part, $wave := dict "base" "-100" "delivery" "100" }}
---
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: tenant-{{ $tenant.metadata.name }}-{{ $part }}
  namespace: argocd
  labels:
    platform.karchistrate.dev/tenant: {{ $tenant.metadata.name }}
    argocd.argoproj.io/environment: {{ $root.Values.environment }}
  annotations:
    argocd.argoproj.io/sync-wave: {{ $wave | quote }}
    argocd.argoproj.io/sync-options: Prune=false
    argocd.argoproj.io/compare-options: IgnoreExtraneous
spec:
  project: tenancy
  source:
    repoURL: {{ $root.Values.settings.repoURL | quote }}
    targetRevision: {{ $root.Values.commit | default $root.Values.settings.revision | quote }}
    path: infrastructure/charts/platform-tenant
    helm:
      releaseName: tenant-{{ $tenant.metadata.name }}-{{ $part }}
      valuesObject:
        part: {{ $part }}
        environment: {{ $root.Values.environment }}
        products: {{ $products | toJson }}
        tenant:
          {{- toYaml $tenant | nindent 10 }}
  destination:
    server: https://kubernetes.default.svc
    namespace: {{ eq $part "base" | ternary (printf "tenant-%s" $tenant.metadata.name) "argocd" }}
  syncPolicy:
    automated: {enabled: true, prune: true, selfHeal: true}
    syncOptions: [ServerSideApply=true]
    retry: {limit: 100, backoff: {duration: 5s, factor: 2, maxDuration: 30s}}
{{- end }}
{{- end }}
{{- end }}
