{{- /*
fill: a file of this folder with the installation's settings in it.
  include "fill" (dict "root" $ "path" "kind/kagent/manifests/networking.yaml")

${settings.domain}, ${settings.aws.region}, ... stand for the keys of
infrastructure/bootstrap/values.schema.json. Everything else stays: {{ }}, ${VARIABLE}, ${secret:...}.
For charts that want the registry in two parts: ghcr.io/karchistrate/images has the
${settings.registryHost} ghcr.io and the ${settings.registryPath} karchistrate/images.
A setting that doesn't exist or is empty is an error, and then Argo CD keeps what is deployed.
*/ -}}
{{- define "fill" -}}
{{- $text := .root.Files.Get .path }}
{{- if not $text }}{{ fail (printf "infrastructure/environments/%s doesn't exist or is empty" .path) }}{{ end }}
{{- $settings := .root.Values.settings | default dict }}
{{- $registry := splitn "/" 2 ($settings.registry | default "") }}
{{- $settings = merge (dict "registryHost" $registry._0 "registryPath" ($registry._1 | default "")) $settings }}
{{- range regexFindAll "\\$\\{settings\\.[^}]*\\}" $text -1 | uniq }}
{{-   $value := $settings }}
{{-   range trimPrefix "${settings." . | trimSuffix "}" | splitList "." }}
{{-     $value = get ($value | default dict) . }}
{{-   end }}
{{-   if or (not $value) (not (kindIs "string" $value)) }}{{ fail (printf "%s: %s is not set" $.path .) }}{{ end }}
{{-   $text = replace . $value $text }}
{{- end }}
{{- /* A comment `# ${tenants.<key>}` becomes what the tenants have there (tenantGrants), or stays a comment. */}}
{{- range regexFindAll "(?m)^ *# \\$\\{tenants\\.[A-Za-z]+\\}$" $text -1 | uniq }}
{{-   $line := . }}
{{-   with get ($.root.Values.tenantGrants | default dict) (regexFind "[A-Za-z]+}$" $line | trimSuffix "}") }}
{{-     $text = replace $line (toYaml . | indent (regexFind "^ *" $line | len)) $text }}
{{-   end }}
{{- end }}
{{- $text }}
{{- end }}
