{{- /* The namespaces of products, which all tenants share: this policy is the only thing between them. */ -}}
{{- define "policy.kafka" }}
{{- $grant := .Values.tenant.spec.grants.kafka | default dict }}
{{- $topics := $grant.prefixes | default list }}
{{- $users := $grant.users | default list }}
{{- $has := has "kafka" (include "tenant.shared" . | fromJsonArray) }}
matchConstraints:
  resourceRules:
    - {apiGroups: ["*"], apiVersions: ["*"], operations: [CREATE, UPDATE, DELETE], resources: ["*"], scope: Namespaced}
matchConditions:
  - name: tenant
    expression: >-
      {{- include "tenant.caller" . | nindent 6 }}
variables:
  # What is there, and what it becomes: neither may be somebody else's.
  - {name: objects, expression: "[object, oldObject].filter(o, o != null)"}
  - {name: topics, expression: {{ $topics | toJson | quote }}}
  - {name: users, expression: {{ $users | toJson | quote }}}
  - name: acls
    expression: >-
      object != null && request.kind.kind == "KafkaUser" ? object.spec.?authorization.?acls.orValue([]) : []
  # Topics, groups and transactional IDs. A literal * means all of them, and doesn't begin with a prefix.
  - name: names
    expression: >-
      variables.acls.filter(a, a.resource.type != "cluster"
      && !variables.topics.exists(p, a.resource.?name.orValue("*").startsWith(p))).map(a, a.resource.type + " " + a.resource.?name.orValue("*"))
  - name: operations
    expression: >-
      variables.acls.filter(a, a.resource.type != "cluster").map(a, a.operations.filter(o, !(o in {{ $grant.operations | default list | toJson }}))).filter(l, l.size() > 0)
  - name: clusterOperations
    expression: >-
      variables.acls.filter(a, a.resource.type == "cluster").map(a, a.operations.filter(o, !(o in {{ $grant.clusterOperations | default list | toJson }}))).filter(l, l.size() > 0)
validations:
  - expression: {{ $has | quote }}
    message: "The tenant {{ .Values.tenant.metadata.name }} may not write anything in the namespace kafka: it has no grant kafka."
  - expression: request.kind.kind in ["KafkaTopic", "KafkaUser"]
    message: "In the namespace kafka a tenant may only write KafkaTopic and KafkaUser, and no grant changes that."
  - expression: >-
      request.kind.kind != "KafkaTopic" || variables.objects.all(o, variables.topics.exists(p, o.metadata.name.startsWith(p)))
    messageExpression: >-
      "The KafkaTopic " + request.name + " isn't one of the tenant {{ .Values.tenant.metadata.name }}: the grant kafka.prefixes has only {{ join ", " $topics }}"
    message: "The name of a KafkaTopic has to begin with a prefix of the grant kafka.prefixes: {{ join ", " $topics }}"
  - expression: >-
      request.kind.kind != "KafkaTopic" || variables.objects.all(o, !has(o.spec.topicName)
      || variables.topics.exists(p, o.spec.topicName.startsWith(p)))
    messageExpression: >-
      "The KafkaTopic " + request.name + " stands for another topic (spec.topicName: "
      + variables.objects.filter(o, has(o.spec.topicName)).map(o, o.spec.topicName).join(", ")
      + "), and the grant kafka.prefixes has only {{ join ", " $topics }}"
    message: "spec.topicName has to begin with a prefix of the grant kafka.prefixes: {{ join ", " $topics }}"
  - expression: >-
      request.kind.kind != "KafkaUser" || variables.objects.all(o, variables.users.exists(p, o.metadata.name.startsWith(p)))
    messageExpression: >-
      "The KafkaUser " + request.name + " isn't one of the tenant {{ .Values.tenant.metadata.name }}: the grant kafka.users has only {{ join ", " $users }}"
    message: "The name of a KafkaUser has to begin with a prefix of the grant kafka.users: {{ join ", " $users }}"
  - expression: variables.names.size() == 0
    messageExpression: >-
      "An ACL is for the " + variables.names[0] + ", and the grant kafka.prefixes has only {{ join ", " $topics }}"
    message: "An ACL is for a name outside of the grant kafka.prefixes: {{ join ", " $topics }}"
  - expression: variables.operations.size() == 0
    messageExpression: >-
      "An ACL allows " + variables.operations[0][0] + ", and the grant kafka.operations has only {{ $grant.operations | default list | join ", " }}"
    message: "An ACL allows an operation that the grant kafka.operations doesn't have."
  - expression: variables.clusterOperations.size() == 0
    messageExpression: >-
      "An ACL allows " + variables.clusterOperations[0][0] + " on the whole cluster, and the grant kafka.clusterOperations has {{ $grant.clusterOperations | default (list "nothing") | join ", " }}"
    message: "An ACL allows an operation on the cluster that the grant kafka.clusterOperations doesn't have."
  - expression: >-
      object == null || request.kind.kind != "KafkaUser" || !has(object.spec.authentication) || !has(object.spec.authentication.password)
      || variables.users.exists(p, object.spec.authentication.password.?valueFrom.?secretKeyRef.?name.orValue("").startsWith(p))
    message: "The password of a KafkaUser may not come from a Secret of somebody else: its name has to begin with a prefix of the grant kafka.users ({{ join ", " $users }})."
{{- end }}

{{- define "policy.keycloak" }}
{{- $grant := .Values.tenant.spec.grants.keycloak | default dict }}
{{- $clients := $grant.clients | default list }}
{{- $has := has "keycloak" (include "tenant.shared" . | fromJsonArray) }}
{{- $hosts := include "tenant.hosts" . }}
matchConstraints:
  resourceRules:
    - {apiGroups: ["*"], apiVersions: ["*"], operations: [CREATE, UPDATE, DELETE], resources: ["*"], scope: Namespaced}
matchConditions:
  - name: tenant
    expression: >-
      {{- include "tenant.caller" . | nindent 6 }}
variables:
  - {name: objects, expression: "[object, oldObject].filter(o, o != null)"}
  - {name: clients, expression: {{ $clients | toJson | quote }}}
  - name: client
    expression: >-
      object == null ? {} : object.spec.?client.orValue({})
  # "+" as a web origin means those of the redirect addresses.
  - name: addresses
    expression: >-
      (variables.client.?redirectUris.orValue([]) + variables.client.?webOrigins.orValue([]).filter(u, u != "+")
      + (has(variables.client.appUrl) ? [variables.client.appUrl] : [])).filter(u, {{ if $hosts }}!u.matches(r"^https://{{ $hosts }}(/[^\s]*)?$"){{ else }}true{{ end }})
  # The realm roles that this client may have: those of the grant, and for a client of polaris.catalogs its own one for Polaris.
  - name: allowed
    expression: >-
      {{ $grant.realmRoles | default list | toJson }} + (object != null && object.metadata.name in {{ include "tenant.polarisClients" . }} ? ["polaris-" + object.metadata.name] : [])
  # Keycloak's operator grants the roles of the field. The annotation is from before 1.4a; nothing reads it any more.
  - name: roles
    expression: >-
      (variables.client.?serviceAccountRoles.orValue([])
      + (object == null ? "" : object.metadata.?annotations[?"platform.karchistrate.dev/service-account-realm-roles"].orValue("")).replace(" ", ",").split(","))
      .filter(r, r != "" && !(r in variables.allowed))
validations:
  - expression: {{ $has | quote }}
    message: "The tenant {{ .Values.tenant.metadata.name }} may not write anything in the namespace keycloak: it has no grant keycloak."
  - expression: request.kind.kind == "KeycloakOIDCClient"
    message: "In the namespace keycloak a tenant may only write KeycloakOIDCClient, and no grant changes that."
  - expression: variables.objects.all(o, variables.clients.exists(p, o.metadata.name.startsWith(p)))
    messageExpression: >-
      "The client " + request.name + " isn't one of the tenant {{ .Values.tenant.metadata.name }}: the grant keycloak.clients has only {{ join ", " $clients }}"
    message: "The name of a client has to begin with a prefix of the grant keycloak.clients: {{ join ", " $clients }}"
  - expression: >-
      object == null || request.kind.kind != "KeycloakOIDCClient" || (object.spec.?realm.orValue("") == "platform" && object.spec.?keycloakCRName.orValue("") == "keycloak")
    message: "A client of a tenant has to be in the realm platform (spec.realm) of keycloak (spec.keycloakCRName), and no grant changes that."
  - expression: variables.addresses.size() == 0
    messageExpression: >-
      "The client uses the address " + string(variables.addresses[0]) + ", and the grant gateway.hostnames has only https:// with: {{ include "tenant.hostsText" . }}"
    message: "A redirect address, web origin or appUrl isn't https:// with a hostname of the grant gateway.hostnames: {{ include "tenant.hostsText" . }}"
  - expression: variables.roles.size() == 0
    messageExpression: >-
      "The client asks for the realm role " + string(variables.roles[0]) + ", and the grant keycloak.realmRoles has {{ $grant.realmRoles | default (list "none") | join ", " }}"
      + (string(variables.roles[0]).startsWith("polaris-") ? ". A client of the grant polaris.catalogs may have polaris-<its own name>" : "")
    message: "The client asks for a realm role that the grant keycloak.realmRoles doesn't have."
  # Otherwise its program would get these roles in the tokens of people who have them, too (docs/adr/0020).
  - expression: >-
      variables.client.?serviceAccountRoles.orValue([]).size() == 0 || variables.client.?loginFlows.orValue([]) == ["SERVICE_ACCOUNT"]
    message: "A client with serviceAccountRoles may only have the login flow SERVICE_ACCOUNT. Make a second client for the people who sign in."
  # All tenants' secrets and the platform's are in this namespace. Those of this one begin with its name (delivery.yaml), and
  # check-tenants.py sees to it that no other name begins like this.
  - expression: >-
      !has(variables.client.auth) || !has(variables.client.auth.secretRef)
      || variables.client.auth.secretRef.?name.orValue("").startsWith("{{ .Values.tenant.metadata.name }}-")
    message: "The secret of a client may not be somebody else's: the name of the Secret has to begin with {{ .Values.tenant.metadata.name }}-. The grant keycloak.clientSecrets makes one, {{ .Values.tenant.metadata.name }}-<name>."
{{- end }}
