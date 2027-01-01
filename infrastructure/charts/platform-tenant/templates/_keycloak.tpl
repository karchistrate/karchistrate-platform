{{- /* clientSecrets: the names of the secrets that a namespace gets. include "tenant.clientSecrets" (dict "root" $ "namespace" "x") */ -}}
{{- define "tenant.clientSecrets" -}}
{{- $names := list }}
{{- if has "keycloak" (include "tenant.shared" .root | fromJsonArray) }}
{{- range (.root.Values.tenant.spec.grants.keycloak).clientSecrets }}
{{-   if has $.namespace .namespaces }}{{ $names = append $names (printf "%s-%s" $.root.Values.tenant.metadata.name .name) }}{{ end }}
{{- end }}
{{- end }}
{{- $names | toJson }}
{{- end }}

{{- /*
What the grant `keycloak` makes besides the right to write clients: realm roles and groups, and the secrets of its clients.
A tenant can't write any of this: in the namespace keycloak it may only write KeycloakOIDCClient.
*/ -}}
{{- define "tenant.keycloak" }}
{{- $tenant := .Values.tenant.metadata.name }}
{{- $grant := .Values.tenant.spec.grants.keycloak | default dict }}
{{- if has "keycloak" (include "tenant.shared" . | fromJsonArray) }}
{{- if or $grant.roles $grant.groups }}
{{- $names := list }}
{{- $groups := list }}
{{- range $grant.roles }}{{ $names = append $names .name }}{{ end }}
{{- range $grant.groups }}{{ $groups = append $groups (dict "name" .name "realmRoles" .roles) }}{{ end }}
# keycloak-realm-reconciler brings this into the realm, and never takes it away again (docs/adr/0015).
apiVersion: v1
kind: ConfigMap
metadata:
  name: tenant-{{ $tenant }}-realm
  namespace: keycloak
  labels:
    {{- include "tenant.labels" . | nindent 4 }}
    platform.karchistrate.dev/realm-content: "true"
data:
  # The scope microprofile-jwt puts realm roles into the claim `groups`.
  realm.json: {{ dict "roles" ($grant.roles | default list) "groups" $groups "scopeMappings" ($names | empty | ternary list (list (dict "clientScope" "microprofile-jwt" "roles" $names))) | toJson | quote }}
---
{{- end }}
{{- if $grant.clientSecrets }}
# The secrets of the tenant's clients. Generated once in the cluster: they are in no repo and no vault.
apiVersion: generators.external-secrets.io/v1alpha1
kind: Password
metadata:
  name: tenant-{{ $tenant }}-client-secret
  namespace: keycloak
  labels:
    {{- include "tenant.labels" . | nindent 4 }}
spec: {length: 48, digits: 12, symbols: 0, noUpper: false, allowRepeat: true}
---
{{- range $grant.clientSecrets }}
# To change it: kubectl -n keycloak delete secret {{ $tenant }}-{{ .name }}
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ $tenant }}-{{ .name }}
  namespace: keycloak
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  refreshPolicy: CreatedOnce
  refreshInterval: 1h0m0s
  target:
    name: {{ $tenant }}-{{ .name }}
    creationPolicy: Owner
    deletionPolicy: Retain
    template:
      engineVersion: v2
      mergePolicy: Replace
      metadata:
        labels:
          {{- include "tenant.labels" $ | nindent 10 }}
          # From 26.8 on, Keycloak's operator reads only Secrets with it.
          operator.keycloak.org/kind: KeycloakOIDCClient
      data:
        client-secret: {{ "{{ .password }}" | quote }}
  dataFrom:
    - sourceRef:
        generatorRef: {apiVersion: generators.external-secrets.io/v1alpha1, kind: Password, name: tenant-{{ $tenant }}-client-secret}
---
{{- end }}
{{- range $namespace := .Values.tenant.spec.grants.namespaces.names }}
{{- $secrets := include "tenant.clientSecrets" (dict "root" $ "namespace" $namespace.name) | fromJsonArray }}
{{- if $secrets }}
# {{ $namespace.name }} gets {{ join ", " $secrets }}. Its account there can read these and no other Secret of the namespace keycloak, not
# even their names. The tenant's pods could use that account, and would read only what they have anyway.
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata:
  name: tenant-{{ $namespace.name }}-client-secrets
  namespace: keycloak
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
rules:
  - apiGroups: [""]
    resources: [secrets]
    resourceNames: {{ $secrets | toJson }}
    verbs: [get]
---
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata:
  name: tenant-{{ $namespace.name }}-client-secrets
  namespace: keycloak
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
roleRef: {apiGroup: rbac.authorization.k8s.io, kind: Role, name: tenant-{{ $namespace.name }}-client-secrets}
subjects:
  - {kind: ServiceAccount, name: platform-client-secrets, namespace: {{ $namespace.name }}}
---
apiVersion: v1
kind: ServiceAccount
metadata:
  name: platform-client-secrets
  namespace: {{ $namespace.name }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
automountServiceAccountToken: false
---
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: platform-client-secrets
  namespace: {{ $namespace.name }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  provider:
    kubernetes:
      remoteNamespace: keycloak
      server:
        url: https://kubernetes.default.svc
        caProvider: {type: ConfigMap, name: kube-root-ca.crt, key: ca.crt}
      auth:
        serviceAccount: {name: platform-client-secrets}
---
{{- range $secrets }}
apiVersion: external-secrets.io/v1
kind: ExternalSecret
metadata:
  name: {{ . }}
  namespace: {{ $namespace.name }}
  labels:
    {{- include "tenant.labels" $ | nindent 4 }}
spec:
  refreshPolicy: Periodic
  refreshInterval: 5m0s
  secretStoreRef: {name: platform-client-secrets, kind: SecretStore}
  target:
    name: {{ . }}
    creationPolicy: Owner
    deletionPolicy: Retain
  data:
    - secretKey: client-secret
      remoteRef: {key: {{ . }}, property: client-secret, conversionStrategy: Default, decodingStrategy: None, metadataPolicy: None}
---
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
{{- end }}
