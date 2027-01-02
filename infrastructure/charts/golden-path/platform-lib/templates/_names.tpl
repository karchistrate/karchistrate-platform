{{- /*
A setting of the installation. Argo CD passes them to every unit of a tenant that is a Helm chart (platform-tenant, delivery.yaml), so
no domain and no registry is in a tenant's repo.
  include "lib.platform" (dict "root" $ "key" "domain")
*/ -}}
{{- define "lib.platform" -}}
{{- $platform := (.root.Values.global | default dict).platform | default dict -}}
{{- get $platform .key | required (printf "global.platform.%s is missing. In Argo CD it comes from the platform. For `helm template`, give it a file with it (infrastructure/charts/golden-path/README.md)" .key) -}}
{{- end }}

{{- /* include "lib.labels" (dict "root" $ "name" <what it is>) */ -}}
{{- define "lib.labels" -}}
app.kubernetes.io/name: {{ .name }}
helm.sh/chart: {{ .root.Chart.Name }}-{{ .root.Chart.Version | replace "+" "_" }}
{{- end }}

{{- /* A Secret that the platform makes for the tenant, by its name in the document: include "lib.secret" (dict "root" $ "name" "github") */ -}}
{{- define "lib.secret" -}}
{{- printf "%s-%s" (include "lib.platform" (dict "root" .root "key" "tenant")) .name -}}
{{- end }}

{{- /* Data that Argo CD never deletes by itself: not when it is out of Git, and not with the Application. */ -}}
{{- define "lib.keep" -}}
argocd.argoproj.io/sync-options: Prune=false,Delete=false
{{- end }}

{{- /* Who signs the tokens of people and programs. */ -}}
{{- define "lib.issuer" -}}
https://iam.{{ include "lib.platform" (dict "root" . "key" "domain") }}/realms/platform
{{- end }}
