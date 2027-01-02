{{- /* What runs in the tenant's own namespaces: images, the network, and what goes to the platform's monitoring. */ -}}
{{- define "tenant.imageMessages" }}
{{- $repositories := include "tenant.repositories" . | fromJsonArray | join ", " }}
messageExpression: >-
  variables.bad[0] == "" ? "The " + request.kind.kind + " " + request.name + " names no image, so its operator would take one from another registry; allowed are {{ $repositories }} and what the grant images.repositories adds"
  : "The image " + string(variables.bad[0]) + " isn't from an allowed registry: allowed are {{ $repositories }} and what the grant images.repositories adds"
message: "An image isn't from an allowed registry: allowed are {{ $repositories }} and what the grant images.repositories adds."
{{- end }}

{{- define "policy.pods" }}
{{- $agents := list }}
{{- range .Values.tenant.spec.grants.namespaces.names }}{{ if has "agents" (.runs | default list) }}{{ $agents = append $agents .name }}{{ end }}{{ end }}
{{- $databases := list }}
{{- range .Values.tenant.spec.grants.buckets }}{{ $databases = concat $databases (.databases | default list) }}{{ end }}
matchConstraints:
  resourceRules:
    - {apiGroups: [""], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [pods, pods/ephemeralcontainers], scope: Namespaced}
    - {apiGroups: [apps], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [deployments, statefulsets], scope: Namespaced}
    - {apiGroups: [batch], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [jobs, cronjobs], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
  # The only pods next to agents are the platform's workers. The tenant can't write any there.
  - {name: not-next-to-agents, expression: {{ printf "!(request.namespace in %s)" ($agents | toJson) | quote }}}
variables:
  - name: spec
    expression: >-
      object.kind == "Pod" ? object.spec
      : object.kind == "CronJob" ? object.spec.jobTemplate.spec.template.spec : object.spec.template.spec
  - name: images
    expression: >-
      (variables.spec.?containers.orValue([]) + variables.spec.?initContainers.orValue([]) + variables.spec.?ephemeralContainers.orValue([])).map(c, c.?image.orValue(""))
      + variables.spec.?volumes.orValue([]).filter(v, has(v.image)).map(v, v.image.?reference.orValue(""))
  - name: bad
    expression: variables.images.filter(i, !{{ include "tenant.repositories" . }}.exists(r, i.startsWith(r)))
validations:
  - expression: variables.bad.size() == 0
    {{- include "tenant.imageMessages" . | trim | nindent 4 }}
  - expression: variables.spec.?priorityClassName.orValue("") == ""
    message: "A tenant's pod may not have a priority class (priorityClassName), because it could push out the platform's pods, and no grant changes that."
  # The scheduler sets it later, with another request.
  - expression: variables.spec.?nodeName.orValue("") == "" || (object.kind == "Pod" && request.operation == "UPDATE")
    message: "A tenant's pod may not choose its node (nodeName), and no grant changes that."
  {{- if $databases }}
  # Whoever has this account can delete the backups (docs/adr/0016). CloudNativePG makes the pods of a database, and the jobs that
  # begin one; their pods are from the job controller. So a job of anybody else is refused, and not its pods. An existing pod can't change it.
  - expression: >-
      (object.kind == "Pod" && request.operation == "UPDATE")
      || !(request.namespace + "/" + variables.spec.?serviceAccountName.orValue("default") in {{ $databases | uniq | sortAlpha | toJson }})
      || request.userInfo.username.startsWith("system:serviceaccount:cnpg-system:")
      || (object.kind == "Pod" && request.userInfo.username == "system:serviceaccount:kube-system:job-controller")
    messageExpression: >-
      "The ServiceAccount " + variables.spec.?serviceAccountName.orValue("default") + " is only for a database (grant buckets.databases), because whoever has it can delete the backups: give this " + object.kind + " an account of its own"
    message: "This ServiceAccount is only for a database (grant buckets.databases): give the program an account of its own."
  {{- end }}
{{- end }}

{{- /* The same rule where an operator makes the pods: refused here, and not only later, where nobody sees it. */ -}}
{{- define "policy.images" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [postgresql.cnpg.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [clusters], scope: Namespaced}
    - {apiGroups: [kafka.strimzi.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [kafkaconnects], scope: Namespaced}
    - {apiGroups: [spark.apache.org], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [sparkapplications], scope: Namespaced}
    - {apiGroups: [argoproj.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [workflowtemplates, cronworkflows, workflows], scope: Namespaced}
    - {apiGroups: [api.kagent.dev], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [harnesses, agents], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
variables:
  - name: database
    expression: >-
      object.kind != "Cluster" ? []
      : (has(object.spec.imageCatalogRef) && object.spec.imageCatalogRef.?kind.orValue("") == "ClusterImageCatalog" ? [] : [object.spec.?imageName.orValue("")])
      + object.spec.?postgresql.?extensions.orValue([]).map(e, e.?image.?reference.orValue(""))
  - name: connect
    expression: >-
      object.kind != "KafkaConnect" ? []
      : [object.spec.?image.orValue("")] + (has(object.spec.rack) ? [object.spec.?clientRackInitImage.orValue("")] : [])
      + object.spec.?plugins.orValue([]).map(p, p.?artifacts.orValue([]).map(a, a.?reference.orValue(""))).flatten()
  - name: sparkConf
    expression: >-
      object.kind != "SparkApplication" ? {} : object.spec.?sparkConf.orValue({})
  - name: spark
    expression: >-
      object.kind != "SparkApplication" ? []
      : ["spark.kubernetes.container.image", "spark.kubernetes.driver.container.image", "spark.kubernetes.executor.container.image"].filter(k, k in variables.sparkConf).map(k, variables.sparkConf[k])
      + (variables.sparkConf.exists(k, k.endsWith("container.image")) ? [] : [""])
      + [object.spec.?driverSpec, object.spec.?executorSpec].map(s, s.?podTemplateSpec.?spec.orValue({}))
        .map(s, (s.?containers.orValue([]) + s.?initContainers.orValue([])).filter(c, has(c.image)).map(c, c.image)).flatten()
  - name: workflow
    expression: >-
      object.kind == "CronWorkflow" ? object.spec.workflowSpec : object.kind in ["Workflow", "WorkflowTemplate"] ? object.spec : {}
  # One with {{ "{{...}}" }} is known only when the step starts: then the policy for pods checks it.
  - name: steps
    expression: >-
      (variables.workflow.?templates.orValue([]) + (has(variables.workflow.templateDefaults) ? [variables.workflow.templateDefaults] : []))
      .map(t, (has(t.container) ? [t.container] : []) + (has(t.script) ? [t.script] : []) + t.?containerSet.?containers.orValue([])
        + t.?initContainers.orValue([]) + t.?sidecars.orValue([])).flatten()
      .filter(c, has(c.image) && !c.image.contains("{{ "{{" }}")).map(c, c.image)
  - name: agent
    expression: >-
      object.kind == "Harness" ? (has(object.spec.workload) && has(object.spec.workload.image) ? [object.spec.workload.image] : [])
      : object.kind == "Agent" ? (object.spec.?template.?inline.?skills.orValue([]) + object.spec.?template.?inline.?plugins.orValue([]))
        .filter(s, has(s.source) && has(s.source.oci)).map(s, s.source.oci) : []
  - name: bad
    expression: >-
      (variables.database + variables.connect + variables.spark + variables.steps + variables.agent)
      .filter(i, !{{ include "tenant.repositories" . }}.exists(r, i.startsWith(r)))
validations:
  - expression: variables.bad.size() == 0
    {{- include "tenant.imageMessages" . | trim | nindent 4 }}
  - expression: object.kind != "KafkaConnect" || !has(object.spec.build)
    message: "A KafkaConnect may not build its image in the cluster (spec.build): build it before, push it to an allowed registry and name it in spec.image."
{{- end }}

{{- define "policy.network" }}
{{- $ports := list }}
{{- range (.Values.tenant.spec.grants.egress | default dict).origins }}{{ $ports = append $ports (regexFind ":[0-9]+$" . | trimPrefix ":" | default "443" | int) }}{{ end }}
matchConstraints:
  resourceRules:
    - {apiGroups: [networking.k8s.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [networkpolicies], scope: Namespaced}
    - {apiGroups: [""], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [services], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
  # The platform's own rules (base.yaml). A tenant can't write an object with this label: policy.platform.
  - name: not-the-baseline
    expression: >-
      {{ include "tenant.caller" . | nindent 6 | trim }}
      || object.metadata.?labels[?"app.kubernetes.io/part-of"].orValue("") != "platform-tenant"
variables:
  - name: egress
    expression: >-
      object.kind == "NetworkPolicy" ? object.spec.?egress.orValue([]) : []
  - name: blocks
    expression: >-
      variables.egress.map(e, e.?to.orValue([]).filter(t, has(t.ipBlock)).map(t, t.ipBlock)).flatten()
  - {name: private, expression: '["10.0.0.0/8", "100.64.0.0/10", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16"]'}
validations:
  - expression: variables.egress.all(e, e.?to.orValue([]).size() > 0)
    message: "An egress rule without `to` opens everything, also the internet: name pods or namespaces. The internet needs the grant egress.origins."
  {{- if $ports }}
  - expression: >-
      variables.egress.all(e, !e.to.exists(t, has(t.ipBlock))
      || (e.?ports.orValue([]).size() > 0 && e.ports.all(p, !has(p.endPort) && p.?port.orValue(0) in {{ $ports | uniq | toJson }})))
    message: "An egress rule with an ipBlock may only have the ports of the grant egress.origins: {{ $ports | uniq | join ", " }}."
  - expression: >-
      variables.blocks.all(b, isCIDR(b.cidr) && cidr(b.cidr).ip().family() == 4 && variables.private.all(p,
      !cidr(b.cidr).containsCIDR(p) && !cidr(p).containsCIDR(b.cidr) || b.?except.orValue([]).exists(x, cidr(x).containsCIDR(p))))
    message: "An ipBlock is only for the internet: it has to be IPv4 and leave out the private networks (except: 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16). For the cluster, name pods or namespaces."
  {{- else }}
  - expression: variables.blocks.size() == 0
    message: "An egress rule with an ipBlock needs the grant egress.origins, which this tenant doesn't have. For the cluster, name pods or namespaces."
  {{- end }}
  - expression: object.kind != "Service" || object.spec.?type.orValue("ClusterIP") != "ExternalName"
    message: "A Service of a tenant may not stand for another address (type ExternalName), and no grant changes that."
  - expression: object.kind != "Service" || object.spec.?externalIPs.orValue([]).size() == 0
    message: "A Service of a tenant may not take over addresses (externalIPs), and no grant changes that."
  - expression: >-
      object.kind != "Service" || !object.metadata.?annotations.orValue({}).exists(k, k.startsWith("external-dns.alpha.kubernetes.io/"))
    message: "A tenant can't ask for a DNS name with an annotation: a route with a hostname of the grant gateway.hostnames gets one."
{{- end }}

{{- define "policy.monitoring" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [""], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [configmaps], scope: Namespaced}
    - {apiGroups: [monitoring.coreos.com], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [podmonitors, servicemonitors, probes, scrapeconfigs, prometheusrules], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
variables:
  - name: endpoints
    expression: >-
      object.kind == "PodMonitor" ? object.spec.?podMetricsEndpoints.orValue([]) : []
validations:
  - expression: >-
      object.kind != "ConfigMap" || !object.metadata.?labels.orValue({}).exists(k, k in ["grafana_dashboard", "grafana_datasource"])
    message: "A ConfigMap of a tenant may not have the label grafana_dashboard or grafana_datasource: all share one Grafana, where it could replace a dashboard of the platform. There is no grant for it yet."
  - expression: object.kind in ["ConfigMap", "PodMonitor"]
    message: "Of the monitoring kinds, a tenant's namespace may only have a PodMonitor, and no grant changes that."
  - expression: >-
      object.kind != "PodMonitor" || !has(object.spec.namespaceSelector)
      || (!object.spec.namespaceSelector.?any.orValue(false) && object.spec.namespaceSelector.?matchNames.orValue([]).all(n, n == request.namespace))
    message: "A PodMonitor may only select pods of its own namespace (spec.namespaceSelector), and no grant changes that."
  - expression: >-
      variables.endpoints.all(e, !has(e.proxyUrl) && !e.?proxyFromEnvironment.orValue(false) && !e.?honorLabels.orValue(false))
    message: "A PodMonitor may not have proxyUrl, proxyFromEnvironment or honorLabels, with which metrics could look like somebody else's. No grant changes that."
  - expression: >-
      variables.endpoints.all(e, e.?relabelings.orValue([]).all(r, !r.?targetLabel.orValue("").startsWith("__") && !(r.?action.orValue("replace").lowerAscii() == "labelmap"))
      && (e.?relabelings.orValue([]) + e.?metricRelabelings.orValue([])).all(r, r.?targetLabel.orValue("") != "namespace"))
    message: "The relabelings of a PodMonitor may not change the address (__...), use labelmap or set the label namespace, and no grant changes that."
{{- end }}

{{- /* Spark's operator reads the application with its own rights and from its own pod. */ -}}
{{- define "policy.spark" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [spark.apache.org], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [sparkapplications, sparkclusters], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
variables:
  - {name: conf, expression: "object.spec.?sparkConf.orValue({})"}
  - name: keys
    expression: >-
      variables.conf.map(k, k).filter(k, k.startsWith("spark.kerberos.") || k.startsWith("spark.submit.") || k == "spark.master" || (k.startsWith("spark.kubernetes.")
      && !k.matches(r"^spark\.kubernetes\.(((driver|executor)\.)?container\.image|container\.image\.pull(Policy|Secrets)|(driver|executor)\.((request|limit)\.cores|podTemplateContainerName|memoryOverheadFactor|(label|annotation|secrets|secretKeyRef|volumes)\..+)|driver\.pod\.name|executor\.podNamePrefix|authenticate\.(driver|executor)\.serviceAccountName|allocation\..+|memoryOverheadFactor|local\.dirs\.tmpfs)$")))
  - name: files
    expression: >-
      ([object.spec.?jars, object.spec.?files, object.spec.?pyFiles, object.spec.?sparkRFiles].filter(f, f.hasValue()).map(f, f.value())
      + ["spark.jars", "spark.files", "spark.archives"].filter(k, k in variables.conf).map(k, variables.conf[k]))
      .map(f, f.split(",")).flatten().filter(f, f != "" && !f.trim().matches("^(local|https?|s3a?|gs)://"))
validations:
  - expression: object.kind == "SparkApplication"
    message: "Of Spark's kinds, a tenant may only have a SparkApplication, and no grant changes that."
  - expression: variables.keys.size() == 0
    messageExpression: >-
      "The sparkConf " + string(variables.keys[0]) + " isn't allowed, because Spark's operator would follow it with its own rights, and no grant changes that"
    message: "A key of sparkConf isn't allowed, because Spark's operator would follow it with its own rights, and no grant changes that."
  - expression: variables.files.size() == 0
    messageExpression: >-
      "Spark's operator would read " + string(variables.files[0]) + " from its own pod: use local:// for a file in the image, or an address like s3a:// or https://"
    message: "A file of a SparkApplication needs local:// (in the image) or an address like s3a:// or https://."
  - expression: object.spec.?driverServiceIngressList.orValue([]).size() == 0
    message: "A SparkApplication may not ask for an Ingress (driverServiceIngressList): use a route with a hostname of the grant gateway.hostnames."
{{- end }}
