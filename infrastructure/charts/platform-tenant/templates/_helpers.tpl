{{- define "tenant.labels" -}}
app.kubernetes.io/part-of: platform-tenant
platform.karchistrate.dev/tenant: {{ .Values.tenant.metadata.name }}
{{- end }}

{{- /*
rules: RBAC rules for some lists of files/kinds.yaml, as YAML. include "tenant.rules" (dict "root" $ "lists" (list "everywhere"))
No deletecollection, and no bind or escalate on Roles: the tenant can't hand out more than it has.
*/ -}}
{{- define "tenant.rules" -}}
{{- $kinds := .root.Files.Get "files/kinds.yaml" | fromYaml }}
{{- range $list := .lists }}
{{- range $group, $names := get $kinds $list }}
- apiGroups: [{{ $group | quote }}]
  resources: [{{ values $names | sortAlpha | join ", " }}]
  verbs: [get, list, watch, create, update, patch, delete]
{{- end }}
{{- end }}
{{- end }}

{{- /* grants: those that have a namespace of a product, and whose product is deployed: kafka, keycloak. */ -}}
{{- define "tenant.shared" -}}
{{- $shared := list }}
{{- range $grant := list "kafka" "keycloak" }}
{{-   if and (hasKey $.Values.tenant.spec.grants $grant) (has $grant $.Values.products) }}{{ $shared = append $shared $grant }}{{ end }}
{{- end }}
{{- $shared | toJson }}
{{- end }}

{{- /*
The shared services that a namespace may connect to, as JSON: its `access`, and what the document says elsewhere. Each
becomes the label access.platform.karchistrate.dev/<service>, which the network policies of the products select.
  kafka       also with runs: [kafkaConnect]
  buckets     the namespaces that a bucket names (on EKS that is S3, and nothing reads the label)
  clickhouse  also those of its SQL users
  opensearch  those that the grant names
Nothing for a gate, and nothing for agents, whose connections come from Substrate's namespace.
  include "tenant.access" (dict "root" $ "namespace" <entry of a namespace>)
*/ -}}
{{- define "tenant.access" -}}
{{- $grants := .root.Values.tenant.spec.grants }}
{{- $name := .namespace.name }}
{{- $runs := .namespace.runs | default list }}
{{- $access := list }}
{{- if not (or .namespace.gate (has "agents" $runs)) }}
{{-   $access = .namespace.access | default list }}
{{-   if and (has "kafkaConnect" $runs) $grants.kafka }}{{ $access = append $access "kafka" }}{{ end }}
{{-   range $service, $entries := dict "buckets" $grants.buckets "clickhouse" ($grants.clickhouse | default dict).databases "opensearch" (list ($grants.opensearch | default dict)) }}
{{-     range $entry := $entries }}
{{-       range concat ($entry.readWrite | default list) ($entry.read | default list) ($entry.databases | default list) }}
{{-         if eq (splitList "/" . | first) $name }}{{ $access = append $access $service }}{{ end }}
{{-       end }}
{{-     end }}
{{-   end }}
{{- end }}
{{- $access | uniq | sortAlpha | toJson }}
{{- end }}

{{- /*
keep: annotations of a namespace and its limits. Taken out of the document it stays, and isn't an error: Argo CD shows
it, deploy-argo-cd.sh names it. The tenant's rights don't stay: Roles are pruned.
*/ -}}
{{- define "tenant.keep" -}}
argocd.argoproj.io/sync-options: Prune=false,Delete=false
argocd.argoproj.io/compare-options: IgnoreExtraneous
{{- end }}
