{{- /*
sources: spec.sources of the Application of one list element, as JSON.
  include "sources" (dict "root" $ "element" <element>)

  type: helm   chart, releaseName, [valuesFile]. The file's content goes into the Application (helm.valuesObject)
  type: path   path, [directoryInclude]: raw manifests. The Application renders them with templates/manifests.yaml
               or a folder with a kustomization.yaml. The Application overrides the images of that file, and
               the files of its ConfigMaps that have settings. It doesn't see those of a base that it includes
               or a folder outside of infrastructure/environments. It can't have settings

An Application gets its settings from here only. None reads a file with settings from Git as it is, so it can't
deploy one before the root Application has filled it in.

targetRevision is the commit that the root Application renders, not its branch. RollingSync syncs an Application
when its revision changes, but not when only its spec does (argoproj/argo-cd#30556). With the branch, an
Application could see a new commit before it gets the values of that commit, and then never sync them.
*/ -}}
{{- define "sources" -}}
{{- $root := .root }}
{{- $element := .element }}
{{- $here := "infrastructure/environments/" }}
{{- $source := dict }}
{{- if eq $element.type "helm" }}
{{-   $values := dict }}
{{-   with $element.valuesFile }}
{{-     $values = include "fill" (dict "root" $root "path" (trimPrefix $here .)) | fromYaml }}
{{-     with $values.Error }}{{ fail (printf "%s: %s" $element.valuesFile .) }}{{ end }}
{{-   end }}
{{-   with get ($root.Values.databases | default dict) $element.releaseName }}{{ $values = mergeOverwrite $values . }}{{ end }}
{{-   $source = dict "path" $element.chart "helm" (dict "releaseName" $element.releaseName) }}
{{-   if $values }}{{ $_ := set $source.helm "valuesObject" $values }}{{ end }}
{{- else if and (eq $element.type "path") (not (hasPrefix $here $element.path)) }}
{{-   $source = dict "path" $element.path }}
{{-   with $element.directoryInclude }}{{ $_ := set $source "directory" (dict "recurse" false "include" .) }}{{ end }}
{{- else if eq $element.type "path" }}
{{-   $folder := trimPrefix $here $element.path }}
{{-   if $root.Files.Get (printf "%s/kustomization.yaml" $folder) }}
{{-     $source = dict "path" $element.path }}
{{-     with include "kustomize" (dict "root" $root "folder" $folder) | fromJson }}{{ $_ := set $source "kustomize" . }}{{ end }}
{{-   else }}
{{-     $files := list }}
{{-     range $path, $_ := $root.Files.Glob (printf "%s/%s" $folder ($element.directoryInclude | default "*.yaml")) }}
{{-       $files = append $files $path }}
{{-     end }}
{{-     if not $files }}{{ fail (printf "%s: no files in %s" $element.name $element.path) }}{{ end }}
{{-     $source = dict "path" (trimSuffix "/" $here) "helm" (dict "releaseName" $element.name
          "valuesObject" (dict "files" $files "settings" $root.Values.settings)) }}
{{-   end }}
{{- else }}
{{-   fail (printf "%s: type is helm or path, not %s" $element.name $element.type) }}
{{- end }}
{{- $revision := $root.Values.commit | default $root.Values.settings.revision }}
{{- list (merge $source (dict "repoURL" $root.Values.settings.repoURL "targetRevision" $revision)) | toJson }}
{{- end }}

{{- /* kustomize: what to override in the kustomization of a folder, as JSON */ -}}
{{- define "kustomize" -}}
{{- $root := .root }}
{{- $folder := .folder }}
{{- $kustomization := include "fill" (dict "root" $root "path" (printf "%s/kustomization.yaml" $folder)) | fromYaml }}
{{- $images := list }}
{{- range $kustomization.images }}
{{-   $images = append $images (printf "%s=%s%s" .name .newName (empty .digest | ternary (printf ":%s" .newTag) (printf "@%s" .digest))) }}
{{- end }}
{{- $patches := list }}
{{- range $kustomization.configMapGenerator }}
{{-   $data := dict }}
{{-   range .files }}
{{-     $key := contains "=" . | ternary (splitList "=" . | first) (base .) }}
{{-     $path := printf "%s/%s" $folder (splitList "=" . | last) }}
{{-     if contains "${settings." ($root.Files.Get $path) }}{{ $_ := set $data $key (include "fill" (dict "root" $root "path" $path)) }}{{ end }}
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
