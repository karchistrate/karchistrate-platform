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
{{- $workerPool := dict }}
{{- if and (has "kagent" $products) (include "tenantNamespaces" (dict "root" $root "run" "agents") | fromJsonArray) }}
{{-   $workerPool = include "workerPool" $root | fromYaml }}
{{- end }}
{{- $snapshots := "" }}
{{- if $root.Values.tenants }}{{ $snapshots = include "snapshots" $root }}{{ end }}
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
        domain: {{ $root.Values.settings.domain | quote }}
        registry: {{ $root.Values.settings.registry | quote }}
        snapshots: {{ $snapshots | quote }}
        {{- if and $workerPool (eq $part "delivery") }}
        workerPool:
          {{- toYaml $workerPool | nindent 10 }}
        {{- end }}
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

{{- /*
The namespaces of all tenants with `runs: [<run>]`, as JSON.
  include "tenantNamespaces" (dict "root" $ "run" <agents, kafkaConnect or spark>)
*/ -}}
{{- define "tenantNamespaces" -}}
{{- $run := .run }}
{{- $names := list }}
{{- range .root.Values.tenants }}
{{-   range .spec.grants.namespaces.names }}
{{-     if has $run (.runs | default list) }}{{ $names = append $names .name }}{{ end }}
{{-   end }}
{{- end }}
{{- $names | sortAlpha | toJson }}
{{- end }}

{{- /*
Four products act only in the namespaces of a list. This adds those of the tenants to it, in the values of the
product's chart. It changes `values` itself and returns nothing. Without tenants it changes nothing.
  include "tenantLists" (dict "root" $ "chart" <the chart's folder> "values" <dict>)
The AppProject of the environment permits these namespaces too (bootstrap/templates/appproject.yaml), because the charts
create Roles in them.
*/ -}}
{{- define "tenantLists" -}}
{{- $values := .values }}
{{- $run := get (dict "kagent" "agents" "substrate" "agents" "strimzi-kafka-operator" "kafkaConnect" "spark-kubernetes-operator" "spark") .chart }}
{{- $names := list }}
{{- if $run }}{{ $names = include "tenantNamespaces" (dict "root" .root "run" $run) | fromJsonArray }}{{ end }}
{{- if not $names }}
{{- else if eq .chart "kagent" }}
{{-   $_ := set $values.global "watchNamespaces" (concat $values.global.watchNamespaces $names | uniq) }}
{{- else if eq .chart "substrate" }}
{{- /* Agents use the platform's ModelConfig, whose key stays in `kagent`. */}}
{{-   $policies := $values.credentialProvider.namespacePolicies }}
{{-   range $names }}{{ $policies = append $policies (dict "atespace" . "allowedNamespaces" (list "kagent")) }}{{ end }}
{{-   $_ := set $values.credentialProvider "namespacePolicies" $policies }}
{{- else if eq .chart "strimzi-kafka-operator" }}
{{-   $_ := set $values "watchNamespaces" (concat $values.watchNamespaces $names | uniq) }}
{{- else }}
{{-   $all := concat $values.workloadResources.namespaces.data $names | uniq }}
{{-   $_ := set $values.workloadResources.namespaces "data" $all }}
{{- /* The operator reads the list only when it starts, so a new one has to replace its pod. */}}
{{-   $_ := set $values.operatorDeployment.operatorPod "annotations" (merge (dict "platform.karchistrate.dev/watched-namespaces" (join "," $all))
        ($values.operatorDeployment.operatorPod.annotations | default dict)) }}
{{- end }}
{{- end }}

{{- /*
The spec of the environment's own WorkerPool, for those of the tenants' agent namespaces: the same worker image, so that an
upgrade of Substrate changes one file. As YAML.
*/ -}}
{{- define "workerPool" -}}
{{- $path := printf "%s/kagent/manifests/runtime/worker-pool.yaml" .Values.environment }}
{{- $spec := dict }}
{{- range regexSplit "(?m)^---.*$" (include "fill" (dict "root" . "path" $path)) -1 }}
{{-   with fromYaml . }}{{ if eq (.kind | default "") "WorkerPool" }}{{ $spec = .spec }}{{ end }}{{ end }}
{{- end }}
{{- if not $spec }}{{ fail (printf "%s has no WorkerPool" $path) }}{{ end }}
{{- omit $spec "template" "replicas" | toYaml }}
{{- end }}

{{- /*
Where Substrate keeps the snapshots of agents: the location of the environment's own Harness without its folder, for the
policy that keeps those of a tenant in the folder of its namespace.
*/ -}}
{{- define "snapshots" -}}
{{- $path := printf "%s/kagent/manifests/runtime/harness.yaml" .Values.environment }}
{{- $location := "" }}
{{- range regexSplit "(?m)^---.*$" (include "fill" (dict "root" . "path" $path)) -1 }}
{{-   with fromYaml . }}{{ if eq (.kind | default "") "Harness" }}{{ $location = .spec.substrate.snapshotPolicy.location }}{{ end }}{{ end }}
{{- end }}
{{- regexFind "^[a-z0-9]+://[^/]+/" $location | required (printf "%s has no Harness with a snapshot location" $path) }}
{{- end }}
