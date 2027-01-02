{{- /* Mistakes that no schema finds. */ -}}
{{- define "app.check" -}}
{{- $v := .Values -}}
{{- if and $v.route.host (not $v.route.callers) }}{{ fail "route.callers has to say who checks the callers: app (the program does) or jwt (the gateway does)" }}{{ end -}}
{{- if and (eq $v.route.callers "jwt") (not (and $v.route.audiences $v.route.roles)) }}{{ fail "route.callers: jwt needs audiences and roles. A token that is for another program, or from somebody without a role, has to be refused" }}{{ end -}}
{{- if $v.client.enabled -}}
{{-   if and (has "STANDARD" $v.client.flows) (not (and $v.route.host $v.client.redirectPaths)) }}{{ fail "client.flows has STANDARD, for people in a browser: it needs route.host and client.redirectPaths" }}{{ end -}}
{{-   if and $v.client.roles (not (has "SERVICE_ACCOUNT" $v.client.flows)) }}{{ fail "client.roles are for the program itself: add SERVICE_ACCOUNT to client.flows" }}{{ end -}}
{{-   if and $v.client.roles (gt (len $v.client.flows) 1) }}{{ fail "client.roles are only for a client that nobody else signs in with: client.flows has to be [SERVICE_ACCOUNT]. Make a second client for the people who sign in" }}{{ end -}}
{{- end -}}
{{- if and (or $v.kafka.produce $v.kafka.consume) (not (and $v.client.enabled (has "SERVICE_ACCOUNT" $v.client.flows))) }}{{ fail "kafka: the program signs in with its client in Keycloak, so it needs client.enabled, and SERVICE_ACCOUNT in client.flows" }}{{ end -}}
{{- if and $v.kafka.consume (not $v.kafka.group) }}{{ fail "kafka.consume needs kafka.group, the name of its consumer group" }}{{ end -}}
{{- if $v.postgres.enabled -}}
{{-   if eq $v.name ($v.postgres.name | default $v.name) }}{{ fail "postgres.name has to be another one than name: its account can delete the backups, so no program may run with it (docs/adr/0016)" }}{{ end -}}
{{- end -}}
{{- end }}

{{- define "app.client" -}}
{{- .Values.client.name | default .Release.Namespace -}}
{{- end }}

{{- /* What the program gets for the parts that are on: {env, volumes, mounts}, as JSON. */ -}}
{{- define "app.uses" -}}
{{- $v := .Values -}}
{{- $env := list -}}{{- $volumes := list -}}{{- $mounts := list -}}
{{- if $v.client.enabled -}}
{{-   $secret := include "lib.secret" (dict "root" . "name" ($v.client.secret | default $v.name)) -}}
{{-   $env = concat $env (list (dict "name" "OIDC_ISSUER" "value" (include "lib.issuer" . | trim)) (dict "name" "OIDC_CLIENT_ID" "value" (include "app.client" .))
        (dict "name" "OIDC_CLIENT_SECRET" "valueFrom" (dict "secretKeyRef" (dict "name" $secret "key" "client-secret")))) -}}
{{- /* On kind, the gateway's certificate can be from a CA of that machine. The file is there also when the certificate is a public one, so a
       program trusts it in addition to the public CAs. */ -}}
{{-   if eq (include "lib.platform" (dict "root" . "key" "environment")) "kind" -}}
{{-     $env = append $env (dict "name" "OIDC_CA_FILE" "value" "/etc/platform/gateway-ca/ca.crt") -}}
{{-     $volumes = append $volumes (dict "name" "gateway-ca" "configMap" (dict "name" "kind-gateway-ca" "optional" true)) -}}
{{-     $mounts = append $mounts (dict "name" "gateway-ca" "mountPath" "/etc/platform/gateway-ca" "readOnly" true) -}}
{{-   end -}}
{{- end -}}
{{- if $v.postgres.enabled -}}
{{-   $db := include "db.names" (dict "Values" $v.postgres "Release" .Release "Chart" .Chart) | fromJson -}}
{{-   $env = concat $env (list (dict "name" "PGHOST" "value" (printf "%s.%s.svc" $db.name .Release.Namespace)) (dict "name" "PGPORT" "value" "5432") (dict "name" "PGDATABASE" "value" $db.database)
        (dict "name" "PGUSER" "valueFrom" (dict "secretKeyRef" (dict "name" $db.secret "key" "username"))) (dict "name" "PGPASSWORD" "valueFrom" (dict "secretKeyRef" (dict "name" $db.secret "key" "password")))
        (dict "name" "PGSSLMODE" "value" "verify-full") (dict "name" "PGSSLROOTCERT" "value" "/etc/platform/database-ca/ca.crt")) -}}
{{- /* Only the certificate: the Secret has the key of the database's TLS too. */ -}}
{{-   $volumes = append $volumes (dict "name" "database-ca" "secret" (dict "secretName" (printf "%s-tls" $db.name) "items" (list (dict "key" "ca.crt" "path" "ca.crt")))) -}}
{{-   $mounts = append $mounts (dict "name" "database-ca" "mountPath" "/etc/platform/database-ca" "readOnly" true) -}}
{{- end -}}
{{- if or $v.kafka.produce $v.kafka.consume -}}
{{-   $env = concat $env (list (dict "name" "KAFKA_BOOTSTRAP_SERVERS" "value" "kafka-kafka-bootstrap.kafka.svc:9096") (dict "name" "KAFKA_CA_FILE" "value" "/etc/platform/kafka-ca/ca.crt")) -}}
{{-   if $v.kafka.group }}{{ $env = append $env (dict "name" "KAFKA_GROUP_ID" "value" $v.kafka.group) }}{{ end -}}
{{-   $volumes = append $volumes (dict "name" "kafka-ca" "configMap" (dict "name" "kafka-ca-bundle")) -}}
{{-   $mounts = append $mounts (dict "name" "kafka-ca" "mountPath" "/etc/platform/kafka-ca" "readOnly" true) -}}
{{- end -}}
{{- if $v.opensearch.enabled -}}
{{-   $opensearch := include "app.opensearch" . | fromYaml -}}
{{-   $env = concat $env $opensearch.env }}{{ $volumes = concat $volumes $opensearch.volumes }}{{ $mounts = concat $mounts $opensearch.mounts -}}
{{- end -}}
{{- dict "env" $env "volumes" $volumes "mounts" $mounts | toJson -}}
{{- end }}

{{- /* For the program and for the job that makes the indices: both are the same ServiceAccount to OpenSearch. */ -}}
{{- define "app.opensearch" -}}
env:
  - {name: OPENSEARCH_URL, value: "https://opensearch.opensearch.svc.cluster.local:9200"}
  - {name: OPENSEARCH_CA_FILE, value: /etc/platform/ca/ca.crt}
  - {name: OPENSEARCH_TOKEN_FILE, value: /var/run/secrets/opensearch/token}
volumes:
  - {name: platform-ca, configMap: {name: platform-ca-bundle}}
  - {name: opensearch, projected: {sources: [{serviceAccountToken: {audience: opensearch, path: token, expirationSeconds: 3600}}]}}
mounts:
  - {name: platform-ca, mountPath: /etc/platform/ca, readOnly: true}
  - {name: opensearch, mountPath: /var/run/secrets/opensearch, readOnly: true}
{{- end }}
