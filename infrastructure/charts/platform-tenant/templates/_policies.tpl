{{- /*
The policies of a tenant (docs/adr/0014, step 1.3a): what RBAC can't check, because it knows kinds but not names or
contents. Kubernetes evaluates them itself (ValidatingAdmissionPolicy); nothing runs for them in the cluster.
What a tenant may do, and how to read a refusal: infrastructure/TENANTS.md. Their tests: scripts/staging/test-policies.py

* One set per tenant, in the same Application as the rights that it limits and in an earlier wave. So the policies are
  there before the rights, they stay as long as the rights do, and a mistake in one stops only this tenant.
* The grants are written into them here. Nothing is looked up, so nothing can be missing.
* In a namespace of a product they go by the account: it is shared. In the tenant's own namespaces they go by the
  namespace, because its pods can have rights there too, and operators create objects for it.

include "tenant.policies" (dict "root" $ "names" (list "kafka") "namespaces" <labels of the namespaces> "wave" "-1")
renders policy.<name> as tenant-<tenant>-<name>, with its binding.

With "gate" <entry of a namespace with a gate>, they are the gate's (docs/adr/0011): tenant-<tenant>-<namespace>-<name>, for
every caller. They outlive the document. Without them, a service that is still there could make a request that says it is
approved already. clean-tenant.sh deletes them after the namespace.
*/ -}}
{{- define "tenant.policies" }}
{{- $root := .root }}
{{- $gate := .gate }}
{{- range $policy := .names }}
{{- $name := $policy }}
{{- if $gate }}{{ $name = printf "%s-%s" $gate.name $policy }}{{ end }}
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicy
metadata:
  name: tenant-{{ $root.Values.tenant.metadata.name }}-{{ $name }}
  labels:
    {{- include "tenant.labels" $root | nindent 4 }}
    {{- if $gate }}
    platform.karchistrate.dev/gate: {{ $gate.name }}
    {{- end }}
  annotations:
    argocd.argoproj.io/sync-wave: {{ $.wave | quote }}
    {{- if $gate }}
    {{- include "tenant.keep" $root | nindent 4 }}
    {{- end }}
spec:
  failurePolicy: Fail
  {{- if $gate }}
  {{- include (printf "policy.gate.%s" $policy) (dict "root" $root "gate" $gate) | trim | nindent 2 }}
  {{- else }}
  {{- include (printf "policy.%s" $policy) $root | trim | nindent 2 }}
  {{- end }}
---
apiVersion: admissionregistration.k8s.io/v1
kind: ValidatingAdmissionPolicyBinding
metadata:
  name: tenant-{{ $root.Values.tenant.metadata.name }}-{{ $name }}
  labels:
    {{- include "tenant.labels" $root | nindent 4 }}
    {{- if $gate }}
    platform.karchistrate.dev/gate: {{ $gate.name }}
    {{- end }}
  annotations:
    argocd.argoproj.io/sync-wave: {{ $.wave | quote }}
    {{- if $gate }}
    {{- include "tenant.keep" $root | nindent 4 }}
    {{- end }}
spec:
  policyName: tenant-{{ $root.Values.tenant.metadata.name }}-{{ $name }}
  validationActions: [Deny]
  matchResources:
    namespaceSelector:
      matchLabels: {{- toYaml $.namespaces | nindent 8 }}
{{- end }}
{{- end }}

{{- /* CEL: is the caller an account of this tenant? Its deployer, or one of its pods. */ -}}
{{- define "tenant.caller" -}}
(request.userInfo.username.startsWith("system:serviceaccount:tenant-{{ .Values.tenant.metadata.name }}:")
|| {{ .Values.tenant.spec.grants.namespaces.prefixes | toJson }}.exists(p, request.userInfo.username.startsWith("system:serviceaccount:" + p)))
{{- end }}

{{- /* A matchCondition: an object in deletion only loses its finalizers. That has to work also if it isn't allowed any more. */ -}}
{{- define "tenant.notFinalizing" -}}
- name: not-only-finalizers
  expression: >-
    request.operation != "UPDATE" || !has(object.metadata.deletionTimestamp)
    || object.?spec != oldObject.?spec || object.?data != oldObject.?data
    || object.metadata.?labels != oldObject.metadata.?labels
    || object.metadata.?annotations != oldObject.metadata.?annotations
{{- end }}

{{- /* The repositories that images may come from: the installation's own registry, and those of the grant. As JSON. */ -}}
{{- define "tenant.repositories" -}}
{{- $own := printf "%s/" (required "registry" .Values.registry | trimSuffix "/") }}
{{- concat (list $own) ((.Values.tenant.spec.grants.images | default dict).repositories | default list) | uniq | toJson }}
{{- end }}

{{- /* A regular expression for the tenant's hostnames, or nothing without the grant. */ -}}
{{- define "tenant.hosts" -}}
{{- $hosts := list }}
{{- range (.Values.tenant.spec.grants.gateway | default dict).hostnames }}
{{-   $hosts = append $hosts (replace "*" "[a-z0-9-]*[a-z0-9]" .) }}
{{- end }}
{{- if $hosts }}({{ join "|" $hosts }})\.{{ required "domain" .Values.domain | replace "." "\\." }}{{ end }}
{{- end }}
{{- define "tenant.hostsText" -}}
{{- $hosts := list }}
{{- range (.Values.tenant.spec.grants.gateway | default dict).hostnames }}{{ $hosts = append $hosts (printf "%s.%s" . $.Values.domain) }}{{ end }}
{{- $hosts | join ", " | default "none" }}
{{- end }}

{{- /* The granted origins, each with and without the port 443. As JSON. */ -}}
{{- define "tenant.origins" -}}
{{- $origins := list }}
{{- range (.Values.tenant.spec.grants.egress | default dict).origins }}
{{-   $origins = append $origins (trimSuffix ":443" .) }}
{{-   if not (regexMatch ":[0-9]+$" .) }}{{ $origins = append $origins (printf "%s:443" .) }}{{ end }}
{{-   if hasSuffix ":443" . }}{{ $origins = append $origins . }}{{ end }}
{{- end }}
{{- $origins | uniq | toJson }}
{{- end }}
{{- define "tenant.originsText" -}}
{{- (.Values.tenant.spec.grants.egress | default dict).origins | default list | join ", " | default "none" }}
{{- end }}

{{- /* A Service in the cluster, as an origin. */ -}}
{{- define "tenant.internal" -}}
^https?://[a-z0-9-]+\.[a-z0-9-]+\.svc(\.cluster\.local)?(:[0-9]+)?$
{{- end }}

{{- /* A Service in one of the tenant's own namespaces, as a hostname. */ -}}
{{- define "tenant.ownService" -}}
{{- $names := list }}
{{- range .Values.tenant.spec.grants.namespaces.names }}{{ $names = append $names .name }}{{ end -}}
^[a-z0-9-]+\.({{ join "|" $names }})\.svc(\.cluster\.local)?$
{{- end }}
