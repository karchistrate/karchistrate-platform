{{- /*
sources: spec.sources of the Application of one list element, as JSON.
  include "sources" (dict "root" $ "element" <element>)

  type: helm   chart, releaseName, [valuesFile]. The file's content goes into the Application (helm.valuesObject)
  type: path   path, [directoryInclude]: raw manifests. The Application renders them with templates/manifests.yaml
               or a folder with a kustomization.yaml. The Application overrides what has settings in it ("kustomize"
               below). A base outside of infrastructure/environments can't have settings
               or a folder outside of infrastructure/environments. It can't have settings

Only products/clickhouse/people gets the people of `settings.clickhouse`. Files can't have a list in them, and nobody else needs it.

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
{{-   include "tenantLists" (dict "root" $root "chart" (base $element.chart) "values" $values) }}
{{-   if eq $element.chart "infrastructure/products/clickhouse/people" }}
{{-     $people := dig "clickhouse" "people" list $root.Values.settings }}
{{-     $names := list }}{{ range $people }}{{ $names = append $names .name }}{{ end }}
{{-     if ne (len $names) (len (uniq $names)) }}{{ fail (printf "settings.clickhouse.people has a name twice: %s" (join ", " $names)) }}{{ end }}
{{-     $_ := set $values "people" $people }}
{{-   end }}
{{-   $source = dict "path" $element.chart "helm" (dict "releaseName" $element.releaseName) }}
{{-   if $values }}{{ $_ := set $source.helm "valuesObject" $values }}{{ end }}
{{- else if and (eq $element.type "path") (not (hasPrefix $here $element.path)) }}
{{-   $source = dict "path" $element.path }}
{{-   with $element.directoryInclude }}{{ $_ := set $source "directory" (dict "recurse" false "include" .) }}{{ end }}
{{- else if eq $element.type "path" }}
{{-   $folder := trimPrefix $here $element.path }}
{{-   if $root.Files.Get (printf "%s/kustomization.yaml" $folder) }}
{{-     $source = dict "path" $element.path }}
{{-     with include "kustomize" (dict "root" $root "folder" $folder "name" $element.name) | fromJson }}{{ $_ := set $source "kustomize" . }}{{ end }}
{{-   else }}
{{-     $files := list }}
{{-     range $path, $_ := $root.Files.Glob (printf "%s/%s" $folder ($element.directoryInclude | default "*.yaml")) }}
{{-       $files = append $files $path }}
{{-     end }}
{{-     if not $files }}{{ fail (printf "%s: no files in %s" $element.name $element.path) }}{{ end }}
{{-     $source = dict "path" (trimSuffix "/" $here) "helm" (dict "releaseName" $element.name
          "valuesObject" (dict "files" $files "settings" (omit $root.Values.settings "clickhouse"))) }}
{{-     range $files }}
{{-       if contains "${tenants." ($root.Files.Get .) }}
{{-         with include "tenantGrants" $root | fromJson }}{{ $_ := set $source.helm.valuesObject "tenantGrants" . }}{{ end }}
{{-       end }}
{{-     end }}
{{-   end }}
{{- else }}
{{-   fail (printf "%s: type is helm or path, not %s" $element.name $element.type) }}
{{- end }}
{{- $revision := $root.Values.commit | default $root.Values.settings.revision }}
{{- list (merge $source (dict "repoURL" $root.Values.settings.repoURL "targetRevision" $revision)) | toJson }}
{{- end }}

{{- /*
kustomize: what to override in the kustomization of a folder, as JSON. Kustomize reads the folder from Git as it is, so
whatever has settings comes a second time, filled in: images, and as patches the files of ConfigMaps, the resources and
the patches of this folder and of the folders below it that it includes. The patches are applied after the folder's own.
*/ -}}
{{- define "kustomize" -}}
{{- $root := .root }}
{{- $kustomization := include "fill" (dict "root" $root "path" (printf "%s/kustomization.yaml" .folder)) | fromYaml }}
{{- $images := list }}
{{- range $kustomization.images }}
{{-   $images = append $images (printf "%s=%s%s" .name .newName (empty .digest | ternary (printf ":%s" .newTag) (printf "@%s" .digest))) }}
{{- end }}
{{- $kustomize := dict }}
{{- if $images }}{{ $_ := set $kustomize "images" $images }}{{ end }}
{{- with include "patches" . | fromJsonArray }}{{ $_ := set $kustomize "patches" . }}{{ end }}
{{- with get ($root.Values.components | default dict) .name }}{{ $_ := set $kustomize "components" . }}{{ end }}
{{- $kustomize | toJson }}
{{- end }}

{{- define "patches" -}}
{{- $root := .root }}
{{- $folder := .folder }}
{{- $file := printf "%s/kustomization.yaml" $folder }}
{{- $patches := list }}
{{- $raw := $root.Files.Get $file | fromYaml }}
{{- range $raw.resources }}
{{-   $path := printf "%s/%s" $folder . | clean }}
{{-   if $root.Files.Get (printf "%s/kustomization.yaml" $path) }}
{{-     if contains "${settings." (($root.Files.Get (printf "%s/kustomization.yaml" $path) | fromYaml).images | toJson) }}
{{-       fail (printf "%s/kustomization.yaml: images with settings belong in %s" $path $file) }}
{{-     end }}
{{-     $patches = concat $patches (include "patches" (dict "root" $root "folder" $path) | fromJsonArray) }}
{{-   else if contains "${settings." ($root.Files.Get $path) }}
{{-     range regexSplit "(?m)^---.*$" (include "fill" (dict "root" $root "path" $path)) -1 }}
{{-       with fromYaml . }}
{{-         $target := dict "kind" .kind "name" .metadata.name }}
{{-         with .metadata.namespace }}{{ $_ := set $target "namespace" . }}{{ end }}
{{-         $patches = append $patches (dict "target" $target "patch" (toYaml .)) }}
{{-       end }}
{{-     end }}
{{-   end }}
{{- end }}
{{- range $raw.configMapGenerator }}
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
{{- $filled := include "fill" (dict "root" $root "path" $file) | fromYaml }}
{{- range $i, $patch := $raw.patches }}
{{-   if contains "${settings." (toJson $patch) }}
{{-     $patch = index $filled.patches $i }}
{{-     if or $patch.path (hasPrefix "-" (trim ($patch.patch | default "-"))) }}{{ fail (printf "%s: a patch with settings has to be inline and a strategic merge" $file) }}{{ end }}
{{-     $patches = append $patches $patch }}
{{-   end }}
{{- end }}
{{- $patches | toJson }}
{{- end }}
