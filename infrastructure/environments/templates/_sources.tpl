{{- /*
sources: spec.sources of the Application of one list element, as JSON.
  include "sources" (dict "root" $ "element" <element>)

  type: helm   chart, releaseName, [valuesFile]
  type: path   path, [directoryInclude]: raw manifests, or a folder with a kustomization.yaml

Without settings in its files, an Application reads them from Git itself. With settings:
  values file     its content goes into the Application (helm.valuesObject)
  raw manifests   the Application renders them with templates/manifests.yaml
  kustomization   its images and the files of its ConfigMaps are overridden (kustomize.images, .patches).
                  Only those of the folder itself: not those of a kustomization that it includes
*/ -}}
{{- define "sources" -}}
{{- $root := .root }}
{{- $element := .element }}
{{- $here := "infrastructure/environments/" }}
{{- $git := dict "repoURL" $root.Values.settings.repoURL "targetRevision" $root.Values.settings.revision }}
{{- $sources := list }}
{{- if eq $element.type "helm" }}
{{-   $helm := dict "releaseName" $element.releaseName }}
{{-   $values := dict }}
{{-   $database := get ($root.Values.databases | default dict) $element.releaseName }}
{{-   with $element.valuesFile }}
{{-     $file := dict "root" $root "path" (trimPrefix $here .) }}
{{-     if or $database (include "has-settings" $file) }}
{{-       $values = include "fill" $file | fromYaml }}
{{-       with $values.Error }}{{ fail (printf "%s: %s" $element.valuesFile .) }}{{ end }}
{{-       $_ := set $helm "valuesObject" (mergeOverwrite $values ($database | default dict)) }}
{{-     else }}
{{-       $_ := set $helm "valueFiles" (list (printf "$values/%s" .)) }}
{{-     end }}
{{-   end }}
{{-   $sources = append $sources (merge (dict "path" $element.chart "helm" $helm) $git) }}
{{-   if $helm.valueFiles }}{{ $sources = append $sources (merge (dict "ref" "values") $git) }}{{ end }}
{{- else if eq $element.type "path" }}
{{-   $source := dict "path" $element.path }}
{{-   $folder := trimPrefix $here $element.path }}
{{-   if $root.Files.Get (printf "%s/kustomization.yaml" $folder) }}
{{-     $kustomize := include "kustomize" (dict "root" $root "folder" $folder) | fromJson }}
{{-     if $kustomize }}{{ $_ := set $source "kustomize" $kustomize }}{{ end }}
{{-   else }}
{{-     $files := list }}
{{-     $filled := false }}
{{-     range $path, $_ := $root.Files.Glob (printf "%s/%s" $folder ($element.directoryInclude | default "*.yaml")) }}
{{-       $files = append $files $path }}
{{-       if include "has-settings" (dict "root" $root "path" $path) }}{{ $filled = true }}{{ end }}
{{-     end }}
{{-     if $filled }}
{{-       $source = dict "path" (trimSuffix "/" $here) "helm" (dict "releaseName" $element.name
            "valuesObject" (dict "files" $files "settings" $root.Values.settings)) }}
{{-     else if $element.directoryInclude }}
{{-       $_ := set $source "directory" (dict "recurse" false "include" $element.directoryInclude) }}
{{-     end }}
{{-   end }}
{{-   $sources = append $sources (merge $source $git) }}
{{- else }}
{{-   fail (printf "%s: type is helm or path, not %s" $element.name $element.type) }}
{{- end }}
{{- $sources | toJson }}
{{- end }}

{{- /* kustomize: what to override in the kustomization of a folder, as JSON */ -}}
{{- define "kustomize" -}}
{{- $root := .root }}
{{- $folder := .folder }}
{{- $kustomization := printf "%s/kustomization.yaml" $folder }}
{{- $images := list }}
{{- if include "has-settings" (dict "root" $root "path" $kustomization) }}
{{-   range (include "fill" (dict "root" $root "path" $kustomization) | fromYaml).images }}
{{-     $images = append $images (printf "%s=%s%s" .name .newName (empty .digest | ternary (printf ":%s" .newTag) (printf "@%s" .digest))) }}
{{-   end }}
{{- end }}
{{- $patches := list }}
{{- range ($root.Files.Get $kustomization | fromYaml).configMapGenerator }}
{{-   $data := dict }}
{{-   range .files }}
{{-     $key := contains "=" . | ternary (splitList "=" . | first) (base .) }}
{{-     $file := dict "root" $root "path" (printf "%s/%s" $folder (splitList "=" . | last)) }}
{{-     if include "has-settings" $file }}{{ $_ := set $data $key (include "fill" $file) }}{{ end }}
{{-   end }}
{{-   if $data }}
{{-     $patches = append $patches (dict "target" (dict "kind" "ConfigMap" "name" .name)
          "patch" (dict "apiVersion" "v1" "kind" "ConfigMap" "metadata" (dict "name" .name) "data" $data | toYaml)) }}
{{-   end }}
{{- end }}
{{- $kustomize := dict }}
{{- if $images }}{{ $_ := set $kustomize "images" $images }}{{ end }}
{{- if $patches }}{{ $_ := set $kustomize "patches" $patches }}{{ end }}
{{- $kustomize | toJson }}
{{- end }}
