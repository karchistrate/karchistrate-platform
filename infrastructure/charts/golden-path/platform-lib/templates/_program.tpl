{{- /*
A program: its account, its Service and its Deployment, from the values that platform-app and platform-mcp share.
  include "lib.program" (dict "root" $ "env" <list> "volumes" <list> "mounts" <list> "gateway" <namespace>)
`env`, `volumes` and `mounts` are what the chart adds for the services that the program uses. `gateway` is for a program that relies on what
its gateway has checked: then only that namespace may connect, and Prometheus to the metrics. Otherwise "".

  * The account has the program's name, so that the tenant's document can name it (buckets, opensearch). It is never that of a database,
    which can delete the backups (docs/adr/0016).
  * It gets no token for the Kubernetes API, runs as an ordinary user without rights, and can write only into `writable`.
*/ -}}
{{- define "lib.program" }}
{{- $root := .root }}
{{- $values := .root.Values }}
{{- $name := $values.name }}
{{- $labels := include "lib.labels" (dict "root" $root "name" $name) }}
{{- $metrics := $values.metrics.port | default $values.port | int }}
{{- $ownPort := ne $metrics (int $values.port) }}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
automountServiceAccountToken: {{ $values.kubernetesToken }}
---
apiVersion: v1
kind: Service
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  selector: {app.kubernetes.io/name: {{ $name }}}
  ports:
    - {name: http, port: {{ $values.port }}, targetPort: http}
{{- with $values.files }}
---
apiVersion: v1
kind: ConfigMap
metadata:
  name: {{ $name }}-files
  labels:
    {{- $labels | nindent 4 }}
data:
  {{- range $path, $content := . }}
  {{ sha256sum $path | trunc 16 }}: {{ $content | quote }}
  {{- end }}
{{- end }}
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  replicas: {{ $values.replicas }}
  {{- if $values.recreate }}
  strategy: {type: Recreate}
  {{- end }}
  selector:
    matchLabels: {app.kubernetes.io/name: {{ $name }}}
  template:
    metadata:
      labels:
        app.kubernetes.io/name: {{ $name }}
        {{- if .gateway }}
        # The platform's rule, which lets in the same namespace and the platform, leaves out pods with this label.
        platform.karchistrate.dev/own-ingress: "true"
        {{- end }}
      {{- with $values.files }}
      annotations:
        checksum/files: {{ toJson . | sha256sum }}
      {{- end }}
    spec:
      serviceAccountName: {{ $name }}
      automountServiceAccountToken: {{ $values.kubernetesToken }}
      securityContext:
        runAsNonRoot: true
        runAsUser: {{ $values.user }}
        runAsGroup: {{ $values.user }}
        fsGroup: {{ $values.user }}
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: {{ $name }}
          image: {{ $values.image }}
          {{- with $values.command }}
          command: {{ toJson . }}
          {{- end }}
          {{- with $values.args }}
          args: {{ toJson . }}
          {{- end }}
          env:
            - {name: POD_NAME, valueFrom: {fieldRef: {fieldPath: metadata.name}}}
            {{- with .env }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
            {{- if $values.traces }}
            # Jaeger has no sign-in: the namespace needs `access: [traces]` in the tenant's document.
            - {name: OTEL_SERVICE_NAME, value: {{ printf "%s/%s" $root.Release.Namespace $name | quote }}}
            - {name: OTEL_EXPORTER_OTLP_PROTOCOL, value: grpc}
            - {name: OTEL_EXPORTER_OTLP_ENDPOINT, value: "http://jaeger-collector.jaeger.svc.cluster.local:4317"}
            {{- end }}
            # Last, so that they can use the others: $(PGHOST).
            {{- range $variable, $value := $values.env }}
            {{- if kindIs "map" $value }}
            - {name: {{ $variable }}, valueFrom: {secretKeyRef: {name: {{ $value.secret }}, key: {{ $value.key }}}}}
            {{- else }}
            - {name: {{ $variable }}, value: {{ $value | toString | quote }}}
            {{- end }}
            {{- end }}
          ports:
            - {name: http, containerPort: {{ $values.port }}}
            {{- if and $values.metrics.enabled $ownPort }}
            - {name: metrics, containerPort: {{ $metrics }}}
            {{- end }}
          {{- with $values.probes.readiness }}
          readinessProbe:
            httpGet: {path: {{ . }}, port: http}
            periodSeconds: 5
          {{- end }}
          {{- with $values.probes.liveness }}
          livenessProbe:
            httpGet: {path: {{ . }}, port: http}
            initialDelaySeconds: 10
            periodSeconds: 20
          {{- end }}
          resources:
            {{- toYaml $values.resources | nindent 12 }}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: [ALL]}
          {{- if or .mounts $values.writable $values.files }}
          volumeMounts:
            {{- range $index, $path := $values.writable }}
            - {name: writable-{{ $index }}, mountPath: {{ $path }}}
            {{- end }}
            {{- range $path, $_ := $values.files }}
            - {name: files, mountPath: {{ $path }}, subPath: {{ sha256sum $path | trunc 16 }}, readOnly: true}
            {{- end }}
            {{- with .mounts }}
            {{- toYaml . | nindent 12 }}
            {{- end }}
          {{- end }}
      {{- if or .volumes $values.writable $values.files }}
      volumes:
        {{- range $index, $_ := $values.writable }}
        - {name: writable-{{ $index }}, emptyDir: {}}
        {{- end }}
        {{- if $values.files }}
        - {name: files, configMap: {name: {{ $name }}-files}}
        {{- end }}
        {{- with .volumes }}
        {{- toYaml . | nindent 8 }}
        {{- end }}
      {{- end }}
{{- if gt (int $values.replicas) 1 }}
---
# One at a time when a node is emptied.
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  maxUnavailable: 1
  selector:
    matchLabels: {app.kubernetes.io/name: {{ $name }}}
{{- end }}
{{- if $values.metrics.enabled }}
{{- include "lib.podMonitor" (dict "root" $root "name" $name "selector" (dict "matchLabels" (dict "app.kubernetes.io/name" $name))
      "port" ($ownPort | ternary "metrics" "http") "path" $values.metrics.path) }}
{{- end }}
{{- if or .gateway $values.allowFrom }}
---
{{- if .gateway }}
# Only the gateway. Everybody else could send the headers that say who calls.
{{- else }}
# The platform lets in the same namespace and the platform itself (NetworkPolicy platform-ingress). This adds namespaces.
{{- end }}
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: {{ $name }}
  labels:
    {{- $labels | nindent 4 }}
spec:
  podSelector:
    matchLabels: {app.kubernetes.io/name: {{ $name }}}
  policyTypes: [Ingress]
  ingress:
    - from:
        {{- range concat (.gateway | empty | ternary list (list .gateway)) $values.allowFrom | uniq }}
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: {{ . }}}}
        {{- end }}
      ports:
        - {protocol: TCP, port: http}
    {{- if and .gateway $values.metrics.enabled }}
    - from:
        - namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: monitoring}}
      ports:
        - {protocol: TCP, port: {{ $ownPort | ternary "metrics" "http" }}}
    {{- end }}
{{- end }}
{{- end }}

{{- /*
Metrics for the platform's Prometheus. Nothing where it isn't installed. Not a ServiceMonitor, which a tenant may not have.
  include "lib.podMonitor" (dict "root" $ "name" <name> "selector" <which pods> "port" <name of the port> "path" "/metrics")
*/ -}}
{{- define "lib.podMonitor" }}
{{- if .root.Capabilities.APIVersions.Has "monitoring.coreos.com/v1/PodMonitor" }}
---
apiVersion: monitoring.coreos.com/v1
kind: PodMonitor
metadata:
  name: {{ .name }}
  labels:
    {{- include "lib.labels" (dict "root" .root "name" .name) | nindent 4 }}
    release: kube-prometheus-stack # what Prometheus selects
spec:
  selector: {{ toJson .selector }}
  podMetricsEndpoints:
    - {port: {{ .port }}, path: {{ .path }}}
{{- end }}
{{- end }}
