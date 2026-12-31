{{/*
Bootstrap chart helpers.
*/}}

{{/*
Resolve the global block with defaults. Usage: {{- $g := include "bootstrap.global" . | fromYaml }}
*/}}
{{- define "bootstrap.global" -}}
repoURL: {{ .Values.global.settings.repoURL | quote }}
targetRevision: {{ .Values.global.settings.revision | quote }}
environment: {{ .Values.global.environment | quote }}
project: {{ .Values.global.project | quote }}
destinationServer: {{ .Values.global.destinationServer | quote }}
valuesRef: {{ .Values.global.valuesRef | default "values" | quote }}
{{- end -}}

{{/*
The account that Argo CD deploys an existing project's Applications with: its own controller, as before
impersonation was turned on (argo-cd.configs.cm, docs/adr/0014). A project without this deploys nothing.
*/}}
{{- define "bootstrap.controllerAccount" -}}
destinationServiceAccounts:
  - server: {{ .Values.global.destinationServer | quote }}
    namespace: "*"
    defaultServiceAccount: {{ printf "argocd:%s" .Values.clusterRbac.controllerServiceAccount | quote }}
{{- end -}}

{{/*
Standard labels applied to bootstrap-rendered objects.
*/}}
{{- define "bootstrap.labels" -}}
app.kubernetes.io/managed-by: {{ .Release.Service }}
app.kubernetes.io/part-of: argocd-bootstrap
argocd.argoproj.io/environment: {{ .Values.global.environment }}
{{- end -}}
