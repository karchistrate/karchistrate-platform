{{- /*
fill: a file of this folder with the installation's settings in it.
  include "fill" (dict "root" $ "path" "kind/kagent/manifests/networking.yaml")

${settings.domain}, ${settings.aws.region}, ... stand for the keys of
infrastructure/bootstrap/values.schema.json. Everything else stays: {{ }}, ${VARIABLE}, ${secret:...}.
A setting that doesn't exist or is empty is an error, and then Argo CD keeps what is deployed.
*/ -}}
{{- define "fill" -}}
{{- $text := .root.Files.Get .path }}
{{- if not $text }}{{ fail (printf "infrastructure/environments/%s doesn't exist or is empty" .path) }}{{ end }}
{{- range regexFindAll "\\$\\{settings\\.[^}]*\\}" $text -1 | uniq }}
{{-   $value := $.root.Values.settings }}
{{-   range trimPrefix "${settings." . | trimSuffix "}" | splitList "." }}
{{-     $value = get ($value | default dict) . }}
{{-   end }}
{{-   if or (not $value) (not (kindIs "string" $value)) }}{{ fail (printf "%s: %s is not set" $.path .) }}{{ end }}
{{-   $text = replace . $value $text }}
{{- end }}
{{- $text }}
{{- end }}

{{- /* has-settings: "true" if a file has something to fill in */ -}}
{{- define "has-settings" -}}
{{- if contains "${settings." (.root.Files.Get .path) }}true{{ end }}
{{- end }}
