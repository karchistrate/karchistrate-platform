{{- /* The gateways, which everybody shares. For their own kinds only the fields that are listed here are allowed. */ -}}
{{- define "policy.routes" }}
{{- $hosts := include "tenant.hosts" . }}
{{- $prefixes := .Values.tenant.spec.grants.namespaces.prefixes }}
matchConstraints:
  resourceRules:
    - {apiGroups: [gateway.networking.k8s.io, gateway.networking.x-k8s.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: ["*"], scope: Namespaced}
    - {apiGroups: [networking.k8s.io], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: [ingresses], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
variables:
  - {name: route, expression: 'object.kind in ["HTTPRoute", "GRPCRoute"]'}
  - {name: parents, expression: "variables.route ? object.spec.?parentRefs.orValue([]) : []"}
  - {name: hostnames, expression: "variables.route ? object.spec.?hostnames.orValue([]) : []"}
  - name: badHostnames
    expression: variables.hostnames.filter(h, {{ if $hosts }}!h.matches(r"^{{ $hosts }}$"){{ else }}true{{ end }})
  - {name: rules, expression: "variables.route ? object.spec.?rules.orValue([]) : []"}
  - name: filters
    expression: >-
      variables.rules.map(r, r.?filters.orValue([]) + r.?backendRefs.orValue([]).map(b, b.?filters.orValue([])).flatten()).flatten()
  - name: backends
    expression: >-
      variables.rules.map(r, r.?backendRefs.orValue([])).flatten()
      + variables.filters.filter(f, has(f.requestMirror)).map(f, f.requestMirror.backendRef)
      + variables.filters.filter(f, has(f.externalAuth)).map(f, f.externalAuth.backendRef)
validations:
  - expression: variables.route
    messageExpression: >-
      "A tenant's namespace may not have a " + object.kind + ", only HTTPRoute and GRPCRoute to the platform's gateways, and no grant changes that"
    message: "A tenant's namespace may only have HTTPRoute and GRPCRoute, and no grant changes that."
  - expression: >-
      !variables.route || (!has(object.spec.useDefaultGateways) && variables.parents.size() > 0
      && variables.parents.all(p, p.?group.orValue("gateway.networking.k8s.io") == "gateway.networking.k8s.io" && p.?kind.orValue("Gateway") == "Gateway"
      && (p.?namespace.orValue("") + "/" + p.name) in ["kgateway-system/platform-gateway", "agentgateway/agentgateway"]))
    message: "A route has to name its gateway in parentRefs: kgateway-system/platform-gateway or agentgateway/agentgateway. No grant changes that."
  - expression: variables.badHostnames.size() == 0
    messageExpression: >-
      "The route takes the hostname " + string(variables.badHostnames[0]) + ", and the grant gateway.hostnames has only {{ include "tenant.hostsText" . }}"
    message: "The route takes a hostname outside of the grant gateway.hostnames: {{ include "tenant.hostsText" . }}"
  - expression: >-
      variables.hostnames.size() > 0 || !variables.parents.exists(p, p.name == "platform-gateway")
    message: "A route on platform-gateway without a hostname would take all of them: name one of the grant gateway.hostnames ({{ include "tenant.hostsText" . }})."
  # agentgateway is reached by its Service's name, so there the path tells whose route it is.
  - expression: >-
      variables.hostnames.size() > 0 || !variables.parents.exists(p, p.name == "agentgateway") || (object.kind == "HTTPRoute"
      && variables.rules.all(r, r.?matches.orValue([]).size() > 0 && r.matches.all(m, m.?path.?type.orValue("PathPrefix") in ["PathPrefix", "Exact"]
      && m.?path.?value.orValue("/").matches(r"^/mcp/(actors/)?({{ join "|" $prefixes }})[a-z0-9-]*[a-z0-9](/[A-Za-z0-9_-][A-Za-z0-9._-]*)*/?$"))))
    message: "A route on agentgateway without a hostname needs a path under /mcp/<name> or /mcp/actors/<name> in each match, and the name begins with a prefix of the grant namespaces.prefixes ({{ join ", " $prefixes }})."
  - expression: variables.backends.all(b, b.?namespace.orValue(request.namespace) == request.namespace)
    message: "A route may only lead to backends in its own namespace, and no grant changes that."
  - expression: >-
      !object.metadata.?annotations.orValue({}).exists(k, k.startsWith("external-dns.alpha.kubernetes.io/"))
    message: "A tenant can't ask for a DNS name with an annotation: a route with a hostname of the grant gateway.hostnames gets one."
{{- end }}

{{- define "policy.gateway" }}
{{- $keycloak := "keycloak-service.keycloak.svc.cluster.local" }}
matchConstraints:
  resourceRules:
    - {apiGroups: [agentgateway.dev, gateway.kgateway.dev], apiVersions: ["*"], operations: [CREATE, UPDATE], resources: ["*"], scope: Namespaced}
matchConditions:
  {{- include "tenant.notFinalizing" . | nindent 2 }}
variables:
  # An object {part of the spec: what may be in it}, as a list: [the part, the fields that are there, those that are allowed].
  - name: spec
    expression: object.spec
  - {name: targets, expression: 'object.kind == "AgentgatewayBackend" ? variables.spec.?mcp.?targets.orValue([]) : []'}
  # The policies that a backend has in itself.
  - name: inline
    expression: >-
      object.kind != "AgentgatewayBackend" ? []
      : (has(variables.spec.policies) ? [variables.spec.policies] : []) + variables.targets.filter(t, has(t.static) && has(t.static.policies)).map(t, t.static.policies)
  - name: auths
    expression: >-
      (variables.inline + (object.kind == "AgentgatewayPolicy" && has(variables.spec.backend) ? [variables.spec.backend] : [])).filter(p, has(p.auth)).map(p, p.auth)
  - name: fields
    expression: >-
      (object.kind == "AgentgatewayBackend" ? (
        variables.spec.map(k, k).filter(k, !(k in ["static", "mcp", "policies"]))
        + (has(variables.spec.static) ? variables.spec.static.map(k, k).filter(k, !(k in ["host", "port"])).map(k, "static." + k) : [])
        + (has(variables.spec.mcp) ? variables.spec.mcp.map(k, k).filter(k, !(k in ["targets", "sessionRouting", "failureMode", "prefixMode"])).map(k, "mcp." + k) : [])
        + variables.targets.map(t, t.?selector.orValue({}).map(k, k).filter(k, k != "services").map(k, "mcp.targets.selector." + k)).flatten()
        + variables.inline.map(p, p.map(k, k).filter(k, !(k in ["auth", "tls", "tcp", "http", "health", "mcp", "sessionAffinity"])).map(k, "policies." + k)).flatten()
        + variables.inline.filter(p, has(p.mcp)).map(p, p.mcp.map(k, k).filter(k, k != "authorization").map(k, "policies.mcp." + k)).flatten()
      ) : object.kind == "AgentgatewayPolicy" ? (
        variables.spec.map(k, k).filter(k, !(k in ["targetRefs", "traffic", "backend"]))
        + variables.spec.?traffic.orValue({}).map(k, k).filter(k, !(k in ["phase", "authorization", "jwtAuthentication", "basicAuthentication", "apiKeyAuthentication", "rateLimit", "transformation",
          "timeouts", "retry", "cors", "csrf", "headerModifiers", "hostRewrite", "directResponse", "buffer", "delay"])).map(k, "traffic." + k)
        + (has(variables.spec.traffic) ? variables.spec.traffic.?rateLimit.orValue({}).map(k, k).filter(k, k != "local").map(k, "traffic.rateLimit." + k) : [])
        + variables.spec.?backend.orValue({}).map(k, k).filter(k, !(k in ["auth", "tls", "tcp", "http", "health", "mcp", "sessionAffinity"])).map(k, "backend." + k)
        + variables.spec.?backend.?mcp.orValue({}).map(k, k).filter(k, k != "authorization").map(k, "backend.mcp." + k)
      ) : object.kind == "TrafficPolicy" ? (
        variables.spec.map(k, k).filter(k, !(k in ["targetRefs", "jwtAuth", "rbac", "timeouts", "retry", "cors", "csrf", "headerModifiers", "buffer", "compression", "rateLimit",
          "transformation", "urlRewrite", "basicAuth", "apiKeyAuth", "autoHostRewrite", "acl", "httpUpgrade"]))
        + variables.spec.?rateLimit.orValue({}).map(k, k).filter(k, k != "local").map(k, "rateLimit." + k)
      ) : object.kind == "GatewayExtension" ? variables.spec.map(k, k).filter(k, !(k in ["type", "jwt"]))
      : ["kind " + object.kind])
      + variables.auths.map(a, a.map(k, k).filter(k, !(k in ["passthrough", "secretRef", "key", "location"])).map(k, "auth." + k)).flatten()
  # Where the gateway connects to.
  - name: hosts
    expression: >-
      object.kind != "AgentgatewayBackend" ? []
      : (has(variables.spec.static) ? [variables.spec.static.?host.orValue("") + ":" + string(variables.spec.static.?port.orValue(443))] : [])
      + variables.targets.filter(t, has(t.static) && !has(t.static.backendRef)).map(t, t.static.?host.orValue("") + ":" + string(t.static.?port.orValue(443)))
  - name: badHosts
    expression: >-
      variables.hosts.filter(h, !h.split(":")[0].matches(r"{{ include "tenant.ownService" . }}")
      && !(h.split(":")[0] in ["idp.ate-system.svc", "idp.ate-system.svc.cluster.local"]) && !(("https://" + h) in {{ include "tenant.origins" . }}))
  # Where it gets the keys for tokens from.
  - name: jwks
    expression: >-
      (object.kind == "AgentgatewayPolicy" ? variables.spec.?traffic.?jwtAuthentication.?providers.orValue([])
      : object.kind == "GatewayExtension" ? variables.spec.?jwt.?providers.orValue([]) : []).filter(p, has(p.jwks) && has(p.jwks.remote)).map(p, p.jwks.remote)
  - name: badKeys
    expression: >-
      variables.jwks.filter(j, has(j.url) && !(isURL(j.url) && (url(j.url).getHostname() == "{{ $keycloak }}"
      || url(j.url).getHostname().matches(r"{{ include "tenant.ownService" . }}")
      || (url(j.url).getScheme() + "://" + url(j.url).getHost()) in {{ include "tenant.origins" . }}))).map(j, j.url)
  # Everything of kgateway that can name a namespace.
  - name: refs
    expression: >-
      variables.jwks.filter(j, has(j.backendRef) && !(j.backendRef.name == "keycloak-service" && j.backendRef.?namespace.orValue("") == "keycloak")).map(j, j.backendRef)
      + (object.kind != "TrafficPolicy" ? [] : [variables.spec.?jwtAuth.?extensionRef, variables.spec.?basicAuth.?secretRef, variables.spec.?apiKeyAuth.?secretRef].filter(r, r.hasValue()).map(r, r.value())
      + [variables.spec.?headerModifiers.?request, variables.spec.?headerModifiers.?response].filter(m, m.hasValue()).map(m, m.value())
        .map(m, (m.?add.orValue([]) + m.?set.orValue([])).filter(h, has(h.secretRef)).map(h, h.secretRef)).flatten())
validations:
  - expression: variables.fields.size() == 0
    messageExpression: >-
      "A tenant's " + object.kind + " may not have " + string(variables.fields[0]) + ", because the gateway would follow it with the platform's rights, and there is no grant for it"
    message: "A field isn't allowed, because the gateway would follow it with the platform's rights, and there is no grant for it."
  - expression: variables.badHosts.size() == 0
    messageExpression: >-
      "The backend leads to " + string(variables.badHosts[0]) + ": it has to be a Service of the tenant (<service>.<namespace>.svc.cluster.local) or an address of the grant egress.origins ({{ include "tenant.originsText" . }})"
    message: "A backend has to be a Service of the tenant or an address of the grant egress.origins: {{ include "tenant.originsText" . }}"
  - expression: variables.badKeys.size() == 0
    messageExpression: >-
      "The keys for tokens come from " + string(variables.badKeys[0]) + ": allowed are Keycloak ({{ $keycloak }}), a Service of the tenant and the grant egress.origins ({{ include "tenant.originsText" . }})"
    message: "The keys for tokens may come from Keycloak ({{ $keycloak }}), a Service of the tenant and the grant egress.origins."
  - expression: variables.refs.all(r, r.?namespace.orValue(request.namespace) == request.namespace)
    message: "A policy of a gateway may only refer to its own namespace, and for keys to keycloak/keycloak-service. No grant changes that."
{{- end }}
