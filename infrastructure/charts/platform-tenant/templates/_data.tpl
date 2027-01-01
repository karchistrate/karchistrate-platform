{{- /*
The grants for data (docs/adr/0017): buckets, polaris, clickhouse and grafana. Each is a job in the namespace of its product, with
the platform's rights there, that makes the product the same as the document: files/grants. The job is also there without the
grant, because then it takes away what the tenant had.
opensearch isn't here: its roles are in the one file with the security of the cluster (environments/templates/_tenants.tpl).

grant: the grant as JSON, or {} if its product isn't deployed. include "tenant.grant" (dict "root" $ "grant" "clickhouse")
*/ -}}
{{- define "tenant.grant" -}}
{{- $products := dict "buckets" (list "rustfs") "polaris" (list "polaris" "keycloak") "clickhouse" (list "clickhouse") "grafana" (list "monitoring" "clickhouse") }}
{{- $grant := get .root.Values.tenant.spec.grants .grant }}
{{- range get $products .grant }}
{{-   if not (has . $.root.Values.products) }}{{ $grant = "" }}{{ end }}
{{- end }}
{{- $grant | default dict | toJson }}
{{- end }}

{{- /* The Keycloak clients that sign in to Polaris, as JSON. Each has the realm role polaris-<client>, and no other client may have it. */ -}}
{{- define "tenant.polarisClients" -}}
{{- $clients := list }}
{{- range (include "tenant.grant" (dict "root" . "grant" "polaris") | fromJson).catalogs }}
{{-   $clients = concat $clients (.readWrite | default list) (.read | default list) }}
{{- end }}
{{- $clients | uniq | sortAlpha | toJson }}
{{- end }}

{{- /*
The SQL users of the tenant's programs, as JSON: [{identity, namespace, name, user, secret}]. secret is in the namespace clickhouse,
and its copy in the tenant's namespace is <tenant>-clickhouse-<name>.
*/ -}}
{{- define "tenant.sqlUsers" -}}
{{- $identities := list }}
{{- range (include "tenant.grant" (dict "root" . "grant" "clickhouse") | fromJson).databases }}
{{-   $identities = concat $identities (.readWrite | default list) (.read | default list) }}
{{- end }}
{{- $users := list }}
{{- range $identities | uniq | sortAlpha }}
{{-   $user := include "tenant.sqlName" . }}
{{-   $users = append $users (dict "identity" . "namespace" (splitList "/" . | first) "name" (splitList "/" . | last) "user" $user
        "secret" (printf "tenant-%s-%s" $.Values.tenant.metadata.name ($user | replace "_" "-"))) }}
{{- end }}
{{- $users | toJson }}
{{- end }}
{{- define "tenant.sqlName" }}{{ . | replace "/" "_" | replace "-" "_" }}{{ end }}

{{- /* The copies of SQL passwords that a namespace gets, as JSON. include "tenant.sqlSecrets" (dict "root" $ "namespace" "x") */ -}}
{{- define "tenant.sqlSecrets" -}}
{{- $secrets := list }}
{{- range include "tenant.sqlUsers" .root | fromJsonArray }}{{ if eq .namespace $.namespace }}{{ $secrets = append $secrets . }}{{ end }}{{ end }}
{{- $secrets | toJson }}
{{- end }}

{{- /*
copy: the account `account` in the namespace `to` may read the secrets of the list, and no other one of the namespace `from`, not
even their names. With its SecretStore, for the ExternalSecrets that come after it.
  include "tenant.copy" (dict "root" $ "from" "keycloak" "to" "x" "role" <name in `from`> "account" <name in `to`> "secrets" (list ...))
*/ -}}
{{- define "tenant.copy" }}
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: {{ .role }}
  namespace: {{ .from }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
rules:
  - apiGroups: [""]
    resources: [secrets]
    resourceNames: {{ .secrets | toJson }}
    verbs: [get]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: {{ .role }}
  namespace: {{ .from }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: {{ .role }}}
subjects:
  - {kind: ServiceAccount, name: {{ .account }}, namespace: {{ .to }}}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ .account }}
  namespace: {{ .to }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: {{ .account }}
  namespace: {{ .to }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
spec:
  provider:
    kubernetes:
      remoteNamespace: {{ .from }}
      server:
        url: https://kubernetes.default.svc
        caProvider: {type: ConfigMap, name: kube-root-ca.crt, key: ca.crt}
      auth:
        serviceAccount: {name: {{ .account }}}
---
{{- end }}

{{- /*
job: one of files/grants, in the namespace of its product. A change of its files or of the grant is a new checksum, so Argo CD
makes the job again. To run it by hand: delete it, and Argo CD makes it again.
  include "tenant.job" (dict "root" $ "name" "polaris" "namespace" "polaris" "scripts" (list "common.py" "polaris.py")
    "grants" <{file: content} for /grants> "image" "python:3.13-slim" "command" (list ...) "user" 65534 "group" 65534
    "env" <list> "volumes" <{name: source}, mounted at /<name>> "podLabels" <dict>)
*/ -}}
{{- define "tenant.job" }}
{{- $name := printf "tenant-%s-%s" .root.Values.tenant.metadata.name .name }}
{{- $scripts := dict }}
{{- range .scripts }}{{ $_ := set $scripts . ($.root.Files.Get (printf "files/grants/%s" .)) }}{{ end }}
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ $name }}-grants
  namespace: {{ .namespace }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
data:
  {{- toYaml .grants | nindent 2 }}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ $name }}-scripts
  namespace: {{ .namespace }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
data:
  {{- toYaml $scripts | nindent 2 }}
---
apiVersion: batch/v1
kind: Job
metadata:
  name: {{ $name }}
  namespace: {{ .namespace }}
  labels:
    {{- include "tenant.labels" .root | nindent 4 }}
    platform.karchistrate.dev/grant: {{ .name }}
  annotations:
    # The last wave, together with the ApplicationSet. Argo CD makes all of a wave before it looks whether one of it works. So a
    # tenant whose repo can't be read loses its grants too, and a product that doesn't work holds up nothing of the tenant.
    argocd.argoproj.io/sync-wave: "2"
    argocd.argoproj.io/sync-options: Force=true,Replace=true
spec:
  # For about half an hour: on a new cluster, the product's own job may still be missing.
  backoffLimit: 12
  template:
    metadata:
      labels:
        {{- include "tenant.labels" .root | nindent 8 }}
        {{- with .podLabels }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      annotations:
        checksum/grants: {{ dict "grants" .grants "scripts" $scripts | toJson | sha256sum }}
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: {{ .user }}
        runAsGroup: {{ .group }}
        fsGroup: {{ .group }}
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: grants
          image: {{ .root.Values.registry }}/{{ .image }}
          command: {{ .command | toJson }}
          env:
            {{- toYaml .env | nindent 12 }}
          volumeMounts:
            - {name: grants, mountPath: /grants, readOnly: true}
            - {name: scripts, mountPath: /scripts, readOnly: true}
            - {name: tmp, mountPath: /tmp}
            {{- range $volume, $_ := .volumes }}
            - {name: {{ $volume }}, mountPath: /{{ $volume }}, readOnly: true}
            {{- end }}
          resources:
            requests: {cpu: 10m, memory: 32Mi}
            limits: {cpu: 500m, memory: 128Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
      volumes:
        - name: grants
          configMap: {name: {{ $name }}-grants}
        - name: scripts
          configMap: {name: {{ $name }}-scripts}
        - name: tmp
          emptyDir: {}
        {{- range $volume, $source := .volumes }}
        - name: {{ $volume }}
          {{- toYaml $source | nindent 10 }}
        {{- end }}
---
{{- end }}
{{- /* A variable from a Secret: include "tenant.env" (list "NAME" "secret" "key") | fromYaml */ -}}
{{- define "tenant.env" }}
name: {{ index . 0 }}
valueFrom: {secretKeyRef: {name: {{ index . 1 }}, key: {{ index . 2 }}}}
{{- end }}

{{- define "tenant.data" }}
{{- $tenant := .Values.tenant.metadata.name }}
{{- $products := .Values.products }}
{{- $python := dict "image" "python:3.13-slim" "user" 65534 "group" 65534 }}
{{- $quiet := dict "name" "PYTHONDONTWRITEBYTECODE" "value" "1" }}
{{- $catalogs := (include "tenant.grant" (dict "root" . "grant" "polaris") | fromJson).catalogs | default list }}
{{- $databases := (include "tenant.grant" (dict "root" . "grant" "clickhouse") | fromJson).databases | default list }}
{{- $roles := (include "tenant.grant" (dict "root" . "grant" "grafana") | fromJson).roles | default list }}
{{- $grafana := and $roles (or $catalogs $databases) | empty | not }}
{{- $users := include "tenant.sqlUsers" . | fromJsonArray }}
{{- if has "rustfs" $products }}
{{- include "tenant.buckets" . }}
{{- end }}
{{- if has "polaris" $products }}
{{- include "tenant.job" (merge (dict "root" $ "name" "polaris" "namespace" "polaris" "scripts" (list "common.py" "polaris.py")
      "command" (list "python3" "/scripts/polaris.py")
      "grants" (dict "grants.json" (dict "tenant" $tenant "catalogs" $catalogs "grafana" $grafana | toJson))
      "env" (list (dict "name" "POLARIS_URL" "value" "http://polaris.polaris.svc.cluster.local:8181") (dict "name" "POLARIS_REALM" "value" "POLARIS")
        (include "tenant.env" (list "POLARIS_ROOT_CLIENT_ID" "polaris-root-credentials" "client-id") | fromYaml)
        (include "tenant.env" (list "POLARIS_ROOT_CLIENT_SECRET" "polaris-root-credentials" "client-secret") | fromYaml) $quiet)) $python) }}
{{- end }}
{{- if has "clickhouse" $products }}
{{- /* What the job gets: names of SQL users, not of namespaces. */}}
{{- $sql := list }}
{{- range $database := $databases }}
{{-   $entry := dict "name" $database.name }}
{{-   range $field := list "readWrite" "read" }}
{{-     $names := list }}
{{-     range get $database $field | default list }}{{ $names = append $names (include "tenant.sqlName" .) }}{{ end }}
{{-     $_ := set $entry $field $names }}
{{-   end }}
{{-   $sql = append $sql $entry }}
{{- end }}
{{- $lakes := list }}
{{- range $catalogs }}{{ $lakes = append $lakes (dict "catalog" .name "database" (printf "%s_lake" (.name | replace "-" "_"))) }}{{ end }}
{{- include "tenant.passwords" (dict "root" . "users" $users "grafana" $grafana) }}
{{- $passwords := list }}
{{- range $users }}{{ $passwords = append $passwords (dict "secret" (dict "name" .secret "items" (list (dict "key" "password" "path" .user)))) }}{{ end }}
{{- if $grafana }}{{ $passwords = append $passwords (dict "secret" (dict "name" (printf "tenant-%s-grafana" $tenant) "items" (list (dict "key" "password" "path" (printf "tenant_%s_grafana" ($tenant | replace "-" "_")))))) }}{{ end }}
{{- $volumes := dict "ca" (dict "secret" (dict "secretName" "clickhouse-server-tls" "items" (list (dict "key" "ca.crt" "path" "ca.crt")))) }}
{{- if $passwords }}{{ $_ := set $volumes "passwords" (dict "projected" (dict "defaultMode" 288 "sources" $passwords)) }}{{ end }}
{{- if and $grafana $lakes }}{{ $_ := set $volumes "lake" (dict "secret" (dict "secretName" "clickhouse-lake-job" "defaultMode" 288)) }}{{ end }}
{{- include "tenant.job" (merge (dict "root" $ "name" "clickhouse" "namespace" "clickhouse" "scripts" (list "common.py" "clickhouse.py")
      "command" (list "python3" "/scripts/clickhouse.py") "podLabels" (dict "platform.karchistrate.dev/clickhouse-client" "true") "volumes" $volumes
      "grants" (dict "grants.json" (dict "tenant" $tenant "databases" $sql "grafana" $grafana "lakes" ($grafana | ternary $lakes list)
        "polaris" (dict "client" "clickhouse" "url" "http://polaris.polaris.svc.cluster.local:8181/api/catalog"
          "tokens" (printf "https://iam.%s/realms/platform/protocol/openid-connect/token" .Values.domain)) | toJson))
      "env" (list (dict "name" "CLICKHOUSE_URL" "value" "https://clickhouse.clickhouse.svc.cluster.local:8443") (dict "name" "CA_FILE" "value" "/ca/ca.crt")
        (include "tenant.env" (list "CLICKHOUSE_USER" "clickhouse-platform-admin" "username") | fromYaml)
        (include "tenant.env" (list "CLICKHOUSE_PASSWORD" "clickhouse-platform-admin" "password") | fromYaml) $quiet)) $python) }}
{{- end }}
{{- if and (has "monitoring" $products) (has "clickhouse" $products) }}
{{- $volumes := dict "ca" (dict "configMap" (dict "name" "platform-ca-bundle")) }}
{{- if $grafana }}{{ $_ := set $volumes "user" (dict "secret" (dict "secretName" (printf "tenant-%s-clickhouse" $tenant) "defaultMode" 288)) }}{{ end }}
{{- include "tenant.job" (merge (dict "root" $ "name" "grafana" "namespace" "monitoring" "scripts" (list "common.py" "grafana.py")
      "command" (list "python3" "/scripts/grafana.py") "volumes" $volumes
      "grants" (dict "grants.json" (dict "tenant" $tenant "grafana" $grafana "clickhouse" (dict "host" "clickhouse.clickhouse.svc.cluster.local") | toJson))
      "env" (list (dict "name" "GRAFANA_URL" "value" "http://kube-prometheus-stack-grafana.monitoring.svc.cluster.local")
        (include "tenant.env" (list "GRAFANA_USER" "grafana-admin-credentials" "admin-user") | fromYaml)
        (include "tenant.env" (list "GRAFANA_PASSWORD" "grafana-admin-credentials" "admin-password") | fromYaml) $quiet)) $python) }}
{{- end }}
{{- end }}
