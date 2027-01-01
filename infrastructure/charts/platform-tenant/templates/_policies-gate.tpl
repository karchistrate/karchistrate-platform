{{- /*
An approval gate (docs/adr/0011): a namespace in which one WorkflowTemplate of the tenant waits for a person. Who makes the
requests isn't trusted, and RBAC isn't enough: a Workflow has no status subresource, so whoever may create one could create
it with the approval done. These go by the namespace, for every caller, administrators included.
  submit   what may be asked for, and that no answer is a rejection
  decide   who may change a request
  results  a step reports only its own result
The names in the approval's form are fixed: TENANTS.md, "An approval gate".
*/ -}}
{{- define "policy.gate.submit" }}
{{- $gate := .gate }}
{{- $name := .gate.gate.template }}
{{- $limits := dict }}
{{- range .gate.gate.parameters }}{{ $_ := set $limits .name (int .maxLength) }}{{ end }}
{{- $parameters := keys $limits | sortAlpha }}
matchConstraints:
  resourceRules:
    - {apiGroups: [argoproj.io], apiVersions: ["*"], operations: [CREATE], resources: [workflows], scope: Namespaced}
    - {apiGroups: [argoproj.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [workflowtemplates], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" .root | nindent 2 }}
variables:
  - {name: request, expression: 'object.kind == "Workflow"'}
  - {name: limits, expression: {{ $limits | toJson | squote }}}
  - name: parameters
    expression: >-
      variables.request ? object.spec.?arguments.?parameters.orValue([]) : []
  # What a person reads before the decision has to be what runs: Argo expands {{ "{{...}}" }}, and control or invisible
  # characters can hide or turn around a part of the text.
  - name: unreadable
    expression: >-
      variables.parameters.filter(p, has(p.value) && type(p.value) == string
      && (p.value.contains("{{ "{{" }}") || p.value.contains("{{ "}}" }}") || p.value.matches(r"[\p{Cc}\p{Cf}\p{Co}\p{Zl}\p{Zp}]"))).map(p, p.name)
  # The templates that wait for a person.
  - name: waiting
    expression: >-
      variables.request ? [] : object.spec.?templates.orValue([]).filter(t, has(t.suspend))
validations:
  - expression: "!variables.request || !has(object.status)"
    message: "A request may not have a status, because it could say that it is approved already."
  - expression: >-
      !variables.request || (object.spec.?workflowTemplateRef.?name.orValue("") == "{{ $name }}"
      && object.spec.workflowTemplateRef.all(k, k == "name") && object.spec.all(k, k in ["workflowTemplateRef", "arguments"]))
    message: "A request in the gate {{ $gate.name }} may only name the WorkflowTemplate {{ $name }} (spec.workflowTemplateRef.name) and its parameters, and no other field of spec."
  - expression: >-
      !variables.request || (object.spec.?arguments.orValue({}).all(k, k == "parameters") && variables.parameters.size() == {{ len $parameters }}
      && variables.limits.all(n, variables.parameters.exists_one(p, p.name == n)) && variables.parameters.all(p, p.all(k, k in ["name", "value"])))
    message: "A request in the gate {{ $gate.name }} has exactly these parameters, each with a name and a value: {{ join ", " $parameters }}."
  - expression: >-
      variables.parameters.all(p, !(p.name in variables.limits) || (has(p.value) && type(p.value) == string && p.value.size() > 0 && p.value.size() <= variables.limits[p.name]))
    message: "The value of a parameter has to be text that isn't empty or too long, and the longest allowed is: {{ range $i, $p := $parameters }}{{ if $i }}, {{ end }}{{ $p }} {{ get $limits $p }}{{ end }} characters."
  - expression: variables.unreadable.size() == 0
    messageExpression: >-
      "The parameter " + string(variables.unreadable[0]) + " has to be one line of plain text, without {{ "{{" }}, {{ "}}" }} and control or invisible characters: an approver has to see what will run"
    message: "A parameter has to be one line of plain text, without {{ "{{" }}, {{ "}}" }} and control or invisible characters."
  - expression: >-
      !variables.request || object.metadata.?name.orValue("").matches("^{{ $name }}-[0-9a-f]{20}$")
    message: "The name of a request has to be {{ $name }}- and 20 digits of 0-9a-f, best a hash of its parameters, so that the same request can't be made twice."
  # argo-server writes the name of the person who decides into labels.
  - expression: >-
      !variables.request || (!has(object.metadata.labels) && !has(object.metadata.finalizers) && !has(object.metadata.ownerReferences)
      && object.metadata.?annotations.orValue({}).all(k, k == "platform.karchistrate.dev/requested-by" && object.metadata.annotations[k].size() <= 256))
    message: "A request may not have labels, finalizers or owners, because Argo writes into labels who decided, and as an annotation only platform.karchistrate.dev/requested-by with up to 256 characters."
  - expression: variables.request || object.metadata.name == "{{ $name }}"
    message: "The gate {{ $gate.name }} may only have the WorkflowTemplate {{ $name }}: another one needs a gate of its own in the tenant document."
  - expression: variables.request || variables.waiting.size() > 0
    message: "The WorkflowTemplate {{ $name }} never waits for a person: one of its templates needs suspend."
  # Argo ends a suspend with a duration by going on. So without an answer, the decision has to be another one than approve.
  - expression: >-
      variables.waiting.all(t, string(t.suspend.?duration.orValue("")) != ""
      && t.?outputs.?parameters.orValue([]).size() == 1 && t.outputs.parameters.all(p, p.name == "approve-or-reject"
      && has(p.valueFrom) && has(p.valueFrom.supplied) && p.valueFrom.?default.orValue("") == "no-answer"))
    message: "No answer has to be a rejection: a template with suspend needs a duration, and as its only output the parameter approve-or-reject with valueFrom: {supplied: {}, default: no-answer}."
  - expression: >-
      variables.waiting.all(t, t.?inputs.?parameters.orValue([]).size() == 1 && t.inputs.parameters.all(p, p.name == "approve-or-reject"
      && p.?default.orValue("") == "choose" && p.?enum.orValue([]) == ["choose", "approve", "reject"]))
    message: "The form of the approval may not preselect an answer: a template with suspend needs as its only input the parameter approve-or-reject with default: choose and enum: [choose, approve, reject]."
{{- end }}

{{- define "policy.gate.decide" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [argoproj.io], apiVersions: ["*"], operations: [UPDATE, DELETE], resources: [workflows], scope: Namespaced}
validations:
  # argo-server acts as the second one for a signed-in approver (argo-workflows/manifests/sso.yaml), not with its own account.
  - expression: >-
      request.operation != "UPDATE" || request.userInfo.username in ["system:serviceaccount:argo-workflows-system:argo-workflows-workflow-controller",
      "system:serviceaccount:argo-workflows-system:argo-workflows-sso-approver"]
    message: "Only an approver who signed in to Argo Workflows can decide about a request in the gate {{ .gate.name }}, and nobody else may change it."
  - expression: >-
      request.operation != "UPDATE" || (object.spec.?workflowTemplateRef == oldObject.spec.?workflowTemplateRef && object.spec.?arguments == oldObject.spec.?arguments)
    message: "The template and the parameters of a request can't change, because they are what a person is asked to approve."
  - expression: >-
      request.operation != "DELETE" || !{{ include "tenant.caller" .root | nindent 6 | trim }}
    message: "A tenant can't delete a request, because it is the record of who decided: Argo deletes it after its time (ttlStrategy)."
{{- end }}

{{- /*
A pod of a workflow can write the result of any step, also "approve" for the step that waits for a person. Argo names a result
<workflow>-<number>, and its pod <workflow>-<template>-<the same number> (workflow/util/pod_name.go, 4.1.0). The API server knows
the pod from its token.
*/ -}}
{{- define "policy.gate.results" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [argoproj.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [workflowtaskresults], scope: Namespaced}
variables:
  - name: pod
    expression: >-
      request.userInfo.username.startsWith("system:serviceaccount:{{ .gate.name }}:")
      ? request.userInfo.?extra[?"authentication.kubernetes.io/pod-name"].orValue([]).join(",") : ""
  - name: workflow
    expression: >-
      object.metadata.?labels[?"workflows.argoproj.io/workflow"].orValue("")
validations:
  - expression: >-
      variables.pod != "" && variables.workflow != "" && variables.pod.startsWith(variables.workflow + "-")
      && object.metadata.name == variables.workflow + "-" + variables.pod.split("-")[variables.pod.split("-").size() - 1]
    messageExpression: >-
      "The result " + object.metadata.name + " doesn't belong to " + (variables.pod == "" ? "a step of this gate" : "the pod " + variables.pod) + ": a step may only report its own result, or it could report an approval"
    message: "A step may only report its own result, or it could report an approval."
{{- end }}
