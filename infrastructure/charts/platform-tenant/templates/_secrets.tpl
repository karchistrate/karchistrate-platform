{{- /*
The grant `secrets` (docs/adr/0018): secrets from outside of the cluster, like the key of an API. Only the operator of the
installation writes their values:
  kind  the Secret <name> in the namespace tenant-<tenant>-vault (base.yaml), which takes the place of Secrets Manager
  EKS   <namePrefix>/tenants/<tenant>/<name> in AWS Secrets Manager
Each one is copied with all its keys, as <tenant>-<name>, into the namespaces that the document lists, and into no other one.

secrets: the names that a namespace gets, as JSON. include "tenant.secrets" (dict "root" $ "namespace" "x")
*/ -}}
{{- define "tenant.secrets" -}}
{{- $names := list }}
{{- if has "shared-infra" .root.Values.products }}
{{- range .root.Values.tenant.spec.grants.secrets }}
{{-   if has $.namespace .namespaces }}{{ $names = append $names .name }}{{ end }}
{{- end }}
{{- end }}
{{- $names | toJson }}
{{- end }}

{{- define "tenant.secretCopies" }}
{{- $tenant := .Values.tenant.metadata.name }}
{{- range $namespace := .Values.tenant.spec.grants.namespaces.names }}
{{- $names := include "tenant.secrets" (dict "root" $ "namespace" $namespace.name) | fromJsonArray }}
{{- if $names }}
{{- with $.Values.secretsManager }}
# It signs in as External Secrets itself, which may read all secrets of the installation. The prefix keeps it in the tenant's folder,
# and the tenant can write neither a store nor an ExternalSecret.
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: platform-secrets
  namespace: {{ $namespace.name }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  provider:
    aws: {service: SecretsManager, region: {{ .region }}, prefix: {{ .prefix | quote }}}
---
{{- else }}
{{- include "tenant.copy" (dict "root" $ "from" (printf "tenant-%s-vault" $tenant) "to" $namespace.name "role" $namespace.name "account" "platform-secrets" "secrets" $names) }}
{{- end }}
{{- range $names }}
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ $tenant }}-{{ . }}
  namespace: {{ $namespace.name }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
  annotations:
    # The last wave, like the jobs of the data grants: a value that nobody has written yet holds up nothing of the tenant.
    argocd.argoproj.io/sync-wave: "2"
spec:
  refreshPolicy: Periodic
  refreshInterval: {{ $.Values.secretsManager | empty | ternary "5m0s" "15m0s" }}
  secretStoreRef: {name: platform-secrets, kind: SecretStore}
  target:
    name: {{ $tenant }}-{{ . }}
    creationPolicy: Owner
    deletionPolicy: Retain
  dataFrom:
    - extract: {key: {{ . }}, conversionStrategy: Default, decodingStrategy: None, metadataPolicy: None}
---
{{- end }}
{{- end }}
{{- end }}
{{- end }}
