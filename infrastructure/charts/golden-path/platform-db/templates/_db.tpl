{{- /* What follows from the values, as JSON. */ -}}
{{- define "db.names" -}}
{{- $name := .Values.name -}}
{{- $plain := $name | replace "-" "_" -}}
{{- dict "name" $name
      "database" (.Values.database | default $plain)
      "owner" (.Values.owner | default .Values.database | default $plain)
      "secret" (include "lib.secret" (dict "root" . "name" (.Values.secret | default $name)))
      "bucket" (.Values.backup.bucket | default (printf "%s-db" .Release.Namespace))
      "image" (.Values.image | default (printf "%s/postgresql:%s" (include "lib.platform" (dict "root" . "key" "registry")) .Chart.AppVersion))
    | toJson -}}
{{- end }}

{{- /*
The generations with all that they need, as a JSON list. The order of a switch (docs/adr/0016): Argo CD waits for everything in a wave
before it begins the next one, except in the last.
  usually      every database is in the last wave. One that fails, sleeps or is being restored would hold up everything after it
  one stopped  0: the one in use runs. 1: the old one stops. 2: the Service changes
*/ -}}
{{- define "db.generations" -}}
{{- $inUse := .Values.inUse -}}
{{- $byName := dict -}}
{{- $switching := false -}}
{{- range .Values.generations -}}
{{-   if hasKey $byName .name }}{{ fail (printf "The generation %s is there twice" .name) }}{{ end -}}
{{-   if eq .name (.from | default "") }}{{ fail (printf "The generation %s can't be restored from itself. Give the new one the next name" .name) }}{{ end -}}
{{-   $_ := set $byName .name . -}}
{{-   if eq (.state | default "running") "stopped" }}{{ $switching = true }}{{ end -}}
{{- end -}}
{{- if not (hasKey $byName $inUse) }}{{ fail (printf "inUse is %s, and generations doesn't have it" $inUse) }}{{ end -}}
{{- if eq ((get $byName $inUse).state | default "running") "stopped" }}{{ fail (printf "%s is in use, so it can't be stopped. To stop its programs too, use `asleep`" $inUse) }}{{ end -}}
{{- /* Connections that are open stay on the old one, and what they write there is lost: so it has to stop in the same pull request. */ -}}
{{- $at := (get $byName $inUse).from | default "" -}}
{{- range .Values.generations -}}
{{-   if and $at (hasKey $byName $at) -}}
{{-     if eq ((get $byName $at).state | default "running") "running" }}{{ fail (printf "%s is in use and was restored from %s, which still runs. Open connections would go on writing into %s. Give it `state: stopped` in the same pull request" $inUse $at $at) }}{{ end -}}
{{-     $at = (get $byName $at).from | default "" -}}
{{-   end -}}
{{- end -}}
{{- $found := list -}}
{{- range .Values.generations -}}
{{-   $state := .state | default "running" -}}
{{-   $wave := "3" -}}
{{-   if $switching }}{{ if eq .name $inUse }}{{ $wave = "0" }}{{ else if eq $state "stopped" }}{{ $wave = "1" }}{{ end }}{{ end -}}
{{-   $found = append $found (merge (dict "name" (printf "%s-%s" $.Values.name .name) "from" (.from | empty | ternary "" (printf "%s-%s" $.Values.name (.from | default ""))) "state" $state "wave" $wave) .) -}}
{{- end -}}
{{- $found | toJson -}}
{{- end }}

{{- /* Where the archive of a generation is, as the plugin wants it: include "db.recovery" (dict "names" $names "from" <generation>) */ -}}
{{- define "db.recovery" -}}
source: {{ .from }}
database: {{ .names.database }}
owner: {{ .names.owner }}
secret: {name: {{ .names.secret }}}
{{- end }}
