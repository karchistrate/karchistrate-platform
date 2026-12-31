{{- /* The platform's own objects in the tenant's namespaces, its agents, and its databases. */ -}}
{{- define "policy.platform" }}
matchConstraints:
  resourceRules:
    - {apiGroups: ["*"], apiVersions: ["*"], operations: [CREATE, UPDATE, DELETE], resources: ["*"], scope: Namespaced}
matchConditions:
  - name: tenant
    expression: >-
      {{- include "tenant.caller" . | nindent 6 }}
validations:
  - expression: >-
      [object, oldObject].filter(o, o != null).all(o, o.?metadata.?labels[?"app.kubernetes.io/part-of"].orValue("") != "platform-tenant"
      && !o.?metadata.?labels[?"platform.karchistrate.dev/tenant"].hasValue())
    messageExpression: >-
      "The " + request.kind.kind + " " + request.name + " has a label of the platform's own objects (platform.karchistrate.dev/tenant or part-of: platform-tenant): a tenant can't write those, and no grant changes that"
    message: "This is an object of the platform: a tenant can't write it, and no grant changes that."
  - expression: >-
      request.kind.kind != "RoleBinding" || object == null
      || object.?subjects.orValue([]).all(s, !(s.name in ["system:anonymous", "system:unauthenticated", "system:authenticated"]))
    message: "A RoleBinding may not give rights to everybody (system:anonymous, system:unauthenticated, system:authenticated), and no grant changes that."
  - expression: >-
      !(request.kind.kind in ["Deployment", "StatefulSet", "Job", "CronJob", "Cluster", "KafkaConnect", "SparkApplication"]) || object == null
      || object.metadata.?labels[?"app.kubernetes.io/name"].orValue("") != ""
    messageExpression: >-
      "The " + request.kind.kind + " " + request.name + " needs the label app.kubernetes.io/name, which tells what it is"
    message: "It needs the label app.kubernetes.io/name, which tells what it is."
{{- end }}

{{- define "policy.agents" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [api.kagent.dev], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [harnesses, agents, modelconfigs, remotemcpservers, egresspolicies], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
variables:
  - {name: spec, expression: "object.spec"}
  - {name: provider, expression: 'object.kind == "ModelConfig" ? variables.spec.?provider.orValue("OpenAI") : ""'}
  - name: modelUrls
    expression: >-
      object.kind != "ModelConfig" ? [] : [variables.spec.?openAI.?baseUrl, variables.spec.?anthropic.?baseUrl, variables.spec.?gemini.?baseUrl, variables.spec.?mistral.?baseUrl,
      variables.spec.?ollama.?host, variables.spec.?azureOpenAI.?azureEndpoint, variables.spec.?foundry.?endpoint, variables.spec.?sapAICore.?baseUrl, variables.spec.?sapAICore.?authUrl]
      .filter(u, u.hasValue()).map(u, u.value()).filter(u, u != "")
  # Without an address a provider has its usual one.
  - name: defaults
    expression: >-
      {"OpenAI": "https://api.openai.com", "Anthropic": "https://api.anthropic.com", "Gemini": "https://generativelanguage.googleapis.com", "Mistral": "https://api.mistral.ai"}
  - name: urls
    expression: >-
      variables.modelUrls + (variables.modelUrls.size() == 0 && variables.provider in variables.defaults ? [variables.defaults[variables.provider]] : [])
      + (object.kind == "RemoteMCPServer" ? [variables.spec.url] : [])
      + (object.kind == "EgressPolicy" ? variables.spec.?destinations.orValue([]).map(d, d.origin) : [])
  - name: origins
    expression: >-
      variables.urls.map(u, isURL(u) ? url(u).getScheme() + "://" + url(u).getHost() : u)
      .filter(o, !o.matches(r"{{ include "tenant.internal" . }}") && !(o in {{ include "tenant.origins" . }}))
  - name: sources
    expression: >-
      object.kind != "Agent" ? [] : (variables.spec.?template.?inline.?skills.orValue([]) + variables.spec.?template.?inline.?plugins.orValue([])).filter(s, has(s.source)).map(s, s.source)
      .map(s, (has(s.git) ? [s.git.url] : []) + (has(s.bucket) ? [s.bucket.s3.endpoint] : [])).flatten()
      .map(u, isURL(u) ? url(u).getScheme() + "://" + url(u).getHost() : u).filter(o, !(o in {{ include "tenant.origins" . }}))
validations:
  - expression: >-
      object.kind != "Harness" || (variables.spec.substrate.snapshotPolicy.location + "/").startsWith("{{ required "snapshots" .Values.snapshots }}" + request.namespace + "/")
      && !variables.spec.substrate.snapshotPolicy.location.contains("..")
    messageExpression: >-
      "The snapshots of a Harness have to be in the folder of its own namespace: {{ .Values.snapshots }}" + request.namespace + "/ and not " + variables.spec.substrate.snapshotPolicy.location
    message: "The snapshots of a Harness have to be in the folder of its own namespace: {{ .Values.snapshots }}<namespace>/"
  - expression: variables.origins.size() == 0
    messageExpression: >-
      "The " + object.kind + " " + request.name + " leads to " + string(variables.origins[0]) + ": it has to be a Service of the cluster (http://<service>.<namespace>.svc) or an address of the grant egress.origins ({{ include "tenant.originsText" . }})"
    message: "An agent may only reach Services of the cluster and the grant egress.origins: {{ include "tenant.originsText" . }}"
  - expression: >-
      !(variables.provider in ["GeminiVertexAI", "AnthropicVertexAI", "Bedrock"]) && !(variables.provider != "" && has(variables.spec.foundry) && has(variables.spec.foundry.endpointFrom))
      && !(variables.provider in ["Ollama", "AzureOpenAI", "Foundry", "SAPAICore"] && variables.modelUrls.size() == 0)
    message: "The address of this model provider isn't in the ModelConfig, so it can't be compared with the grant egress.origins: use a ModelConfig of the platform, or a provider with an address."
  - expression: variables.sources.size() == 0
    messageExpression: >-
      "A skill or plugin comes from " + string(variables.sources[0]) + ", and the grant egress.origins has {{ include "tenant.originsText" . }}"
    message: "A skill or plugin may only come from an allowed registry (oci) or an address of the grant egress.origins."
{{- end }}

{{- /*
A database, its volumes and its backups are deleted only after a person has confirmed it, with an annotation that no
account of a program can set. The way to do that: scripts/bootstrap/clean-tenant.sh confirm.
Not asked:
  * the namespace controller and the garbage collector (kube-system), so deleting a whole namespace works
  * CloudNativePG, which replaces volumes and removes old backups
  * the group below. Emergency exit: it needs no update of the object, so it also works if the operator's webhook doesn't.
    Nobody is in it. An administrator can act as it: infrastructure/TENANTS.md
*/ -}}
{{- define "policy.databases" }}
{{- $key := "platform.karchistrate.dev/confirm-delete" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [postgresql.cnpg.io], apiVersions: ["*"], operations: [CREATE, UPDATE, DELETE], resources: [clusters, scheduledbackups, backups], scope: Namespaced}
    - {apiGroups: [barmancloud.cnpg.io], apiVersions: ["*"], operations: [CREATE, UPDATE, DELETE], resources: [objectstores], scope: Namespaced}
    - {apiGroups: [""], apiVersions: ["*"], operations: [CREATE, UPDATE, DELETE], resources: [persistentvolumeclaims], scope: Namespaced}
matchConditions:
  - name: a-database
    expression: >-
      request.kind.kind != "PersistentVolumeClaim"
      || (oldObject != null ? oldObject : object).metadata.?labels[?"cnpg.io/cluster"].hasValue()
  - name: not-the-cluster-itself
    expression: >-
      !request.userInfo.username.startsWith("system:serviceaccount:kube-system:") && !request.userInfo.username.startsWith("system:serviceaccount:cnpg-system:")
  - name: not-break-glass
    expression: >-
      !("karchistrate:break-glass" in request.userInfo.?groups.orValue([]))
variables:
  - name: before
    expression: >-
      oldObject == null ? "" : oldObject.metadata.?annotations[?"{{ $key }}"].orValue("")
  - name: after
    expression: >-
      object == null ? "" : object.metadata.?annotations[?"{{ $key }}"].orValue("")
  # In days; 0 keeps everything.
  - name: retention
    expression: >-
      [oldObject, object].map(o, o == null ? "" : has(o.spec) ? o.spec.?retentionPolicy.orValue(o.spec.?backup.?retentionPolicy.orValue("")) : "")
      .map(r, r == "" ? 0 : int(r.substring(0, r.size() - 1)) * (r.endsWith("m") ? 30 : r.endsWith("w") ? 7 : 1))
validations:
  # Not request.name: that is empty when somebody deletes all of a kind at once.
  - expression: request.operation != "DELETE" || variables.before == oldObject.metadata.name
    messageExpression: >-
      "The " + request.kind.kind + " " + oldObject.metadata.name + " is a database or belongs to one: the platform's owner has to confirm its deletion, with scripts/bootstrap/clean-tenant.sh confirm " + request.namespace + " " + request.kind.kind.lowerAscii() + "/" + oldObject.metadata.name
    message: "This is a database or belongs to one: the platform's owner has to confirm its deletion, with scripts/bootstrap/clean-tenant.sh confirm."
  - expression: >-
      object == null || variables.after == "" || variables.after == variables.before || !request.userInfo.username.startsWith("system:serviceaccount:")
    message: "Only a person can confirm a deletion ({{ $key }}), not an account of a program and not a file in Git."
  - expression: >-
      request.operation != "UPDATE" || !request.userInfo.username.startsWith("system:serviceaccount:")
      || variables.retention[1] == 0 || (variables.retention[0] != 0 && variables.retention[1] >= variables.retention[0])
    message: "A shorter retentionPolicy deletes backups, so the platform's owner has to set the same value on the cluster (infrastructure/TENANTS.md)."
{{- end }}
