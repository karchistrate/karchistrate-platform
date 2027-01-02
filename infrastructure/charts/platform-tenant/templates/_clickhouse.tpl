{{- /*
The passwords of the tenant's SQL users. Generated once in the cluster, in the namespace clickhouse: they are in no repo and no
vault. The job there makes the users with them, and each program has a copy of its own in its namespace.
  include "tenant.passwords" (dict "root" $ "users" <tenant.sqlUsers> "grafana" <whether the tenant has its own Grafana>)
*/ -}}
{{- define "tenant.passwords" }}
{{- $ := .root }}
{{- $tenant := $.Values.tenant.metadata.name }}
{{- $reader := dict "user" (printf "tenant_%s_grafana" ($tenant | replace "-" "_")) "secret" (printf "tenant-%s-grafana" $tenant) }}
{{- $all := .users }}
{{- if .grafana }}{{ $all = append $all $reader }}{{ end }}
{{- if $all }}
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: tenant-{{ $tenant }}-sql
  namespace: clickhouse
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec: {length: 40, digits: 10, symbols: 0, noUpper: false, allowRepeat: true}
---
{{- end }}
{{- range $all }}
# To change it: platforms/clickhouse/README.md, "Rotate"
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ .secret }}
  namespace: clickhouse
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  refreshPolicy: CreatedOnce
  refreshInterval: 1h0m0s
  target:
    name: {{ .secret }}
    creationPolicy: Owner
    deletionPolicy: Retain
    template:
      engineVersion: v2
      mergePolicy: Replace
      metadata:
        labels:
          {{- include "tenant.labels" $ | nindent 10 }}
      data:
        username: {{ .user }}
        password: {{ "{{ .password }}" | quote }}
  dataFrom:
    - sourceRef:
        generatorRef: {apiVersion: generators.external-secrets.io/v1alpha1, kind: Password, name: tenant-{{ $tenant }}-sql}
---
{{- end }}
{{- range $namespace := $.Values.tenant.spec.grants.namespaces.names }}
{{- with include "tenant.sqlSecrets" (dict "root" $ "namespace" $namespace.name) | fromJsonArray }}
{{- $secrets := list }}
{{- range . }}{{ $secrets = append $secrets .secret }}{{ end }}
{{- include "tenant.copy" (dict "root" $ "from" "clickhouse" "to" $namespace.name "role" (printf "tenant-%s-sql" $namespace.name) "account" "platform-clickhouse" "secrets" $secrets) }}
{{- range $user := . }}
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ $tenant }}-clickhouse-{{ .name }}
  namespace: {{ .namespace }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  refreshPolicy: Periodic
  refreshInterval: 5m0s
  secretStoreRef: {name: platform-clickhouse, kind: SecretStore}
  target:
    name: {{ $tenant }}-clickhouse-{{ .name }}
    creationPolicy: Owner
    deletionPolicy: Retain
    template:
      engineVersion: v2
      mergePolicy: Replace
      data:
        # 8443 is HTTPS, 9440 the native protocol with TLS. The CA is in the ConfigMap platform-ca-bundle.
        host: clickhouse.clickhouse.svc.cluster.local
        url: https://clickhouse.clickhouse.svc.cluster.local:8443
        username: {{ "{{ .username }}" | quote }}
        password: {{ "{{ .password }}" | quote }}
  data:
    {{- range $key := list "username" "password" }}
    - secretKey: {{ $key }}
      remoteRef: {key: {{ $user.secret }}, property: {{ $key }}, conversionStrategy: Default, decodingStrategy: None, metadataPolicy: None}
    {{- end }}
---
{{- end }}
{{- end }}
{{- end }}
{{- if .grafana }}
{{- include "tenant.copy" (dict "root" $ "from" "clickhouse" "to" "monitoring" "role" (printf "tenant-%s-grafana" $tenant) "account" (printf "tenant-%s-clickhouse" $tenant) "secrets" (list $reader.secret)) }}
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: tenant-{{ $tenant }}-clickhouse
  namespace: monitoring
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  refreshPolicy: Periodic
  refreshInterval: 5m0s
  secretStoreRef: {name: tenant-{{ $tenant }}-clickhouse, kind: SecretStore}
  target:
    name: tenant-{{ $tenant }}-clickhouse
    creationPolicy: Owner
    deletionPolicy: Retain
  data:
    {{- range $key := list "username" "password" }}
    - secretKey: {{ $key }}
      remoteRef: {key: {{ $reader.secret }}, property: {{ $key }}, conversionStrategy: Default, decodingStrategy: None, metadataPolicy: None}
    {{- end }}
---
{{- end }}
{{- end }}
