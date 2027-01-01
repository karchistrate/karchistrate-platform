{{- /* The namespaces that need Kafka's CA as a Secret, as JSON: those of KafkaConnect, which takes it from nothing else. */ -}}
{{- define "tenant.kafkaCa" -}}
{{- $names := list }}
{{- if has "kafka" (include "tenant.shared" . | fromJsonArray) }}
{{- range .Values.tenant.spec.grants.namespaces.names }}
{{-   if has "kafkaConnect" (.runs | default list) }}{{ $names = append $names .name }}{{ end }}
{{- end }}
{{- end }}
{{- $names | toJson }}
{{- end }}

{{- /*
Every namespace with access to Kafka has its CA in the ConfigMap kafka-ca-bundle (the trust bundle of the Kafka tier). This is
the same certificate under the same name as a Secret. trust-manager could write Secrets too, but then it may read all
Secrets of the cluster. This account reads one, and there is no private key in it.
*/ -}}
{{- define "tenant.kafka" }}
{{- $tenant := .Values.tenant.metadata.name }}
{{- with include "tenant.kafkaCa" . | fromJsonArray }}
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: tenant-{{ $tenant }}-kafka-ca
  namespace: kafka
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
# Of the Kafka tier: get on the Secret kafka-cluster-ca-cert.
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: kafka-cluster-ca-reader}
subjects:
  {{- range . }}
  - {kind: ServiceAccount, name: platform-kafka-ca, namespace: {{ . }}}
  {{- end }}
---
{{- range . }}
apiVersion: v1
kind: ServiceAccount
metadata:
  name: platform-kafka-ca
  namespace: {{ . }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: platform-kafka-ca
  namespace: {{ . }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  provider:
    kubernetes:
      remoteNamespace: kafka
      server:
        url: https://kubernetes.default.svc
        caProvider: {type: ConfigMap, name: kube-root-ca.crt, key: ca.crt}
      auth:
        serviceAccount: {name: platform-kafka-ca}
---
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: kafka-ca-bundle
  namespace: {{ . }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  refreshPolicy: Periodic
  refreshInterval: 15m0s
  secretStoreRef: {name: platform-kafka-ca, kind: SecretStore}
  target:
    name: kafka-ca-bundle
    creationPolicy: Owner
    deletionPolicy: Retain
  data:
    - secretKey: ca.crt
      remoteRef: {key: kafka-cluster-ca-cert, property: ca.crt, conversionStrategy: Default, decodingStrategy: None, metadataPolicy: None}
---
{{- end }}
{{- end }}
{{- end }}
