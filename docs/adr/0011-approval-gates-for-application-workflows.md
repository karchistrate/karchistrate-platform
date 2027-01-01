# 0011. Approval gates for application workflows

* **Status:** Accepted (owner approved the design 2026-12-23; verified on the kind cluster 2026-12-24)
* **Date:** 2026-12-23
* **Roadmap step:** E.8 (first use; Steps 5.3 and 5.4 build on it), 1.3b (a part of the platform)
* **Changed:** 2026-12-31 in Step 1.3b (owner agreed): a tenant asks for a gate in its document, one approver account for all gates, and the
  platform checks what was only the application's promise. See [Gates of tenants](#gates-of-tenants-step-13b)

## Context
An agent may propose an action, and a person must approve it before anything happens (plan §1.7). The first case is
karchistrate-workloads `examples/08-approval-gate`: a tool server submits an Argo Workflow with a `suspend` step, and a
person resumes it in the Argo Workflows UI. The caller isn't trusted: not the model, not the agent's sandbox, and as
little as possible the tool server.

Facts, checked in the source of Argo Workflows v4.1.0 and kagent 1.0.0 and on a throwaway cluster:

* **`create workflows` includes approving.** The Workflow CRD has no status subresource, and a Workflow's status holds
  the state of its steps. A caller that may create one can create it with the approval step already done, and with the
  labels that name an approver. Without a policy, such a workflow ran its gated step, "approved by" an invented name.
* **RBAC can't tell a resume from another update.** Resuming, setting a decision and stopping are updates of the whole
  object.
* **An agent namespace is no place for a gate.** kagent's chart gives its tool server every right in each namespace that
  kagent watches ([ADR 0008](0008-kagent-agents-in-application-namespaces.md)), and that server has no login.
* **Argo resumes a timed suspend.** `suspend.duration` ends with the step *succeeded*.
* **SSO accounts live in argo-server's namespace.** It picks one ServiceAccount per user, by precedence, from
  `argo-workflows-system`. With `--namespaced`, it doesn't look into the workflow's namespace.
* **`--namespaced` limits the UI's lists, not its access.** A workflow's own page and the calls to read, set, resume and
  stop use the namespace in the URL and the user's ServiceAccount. Tried in a browser, from the signed-out link on.
* **argo-server records the person.** On a resume it writes the username, the user id and the action from the verified
  login into labels of the workflow, and it does so with the user's ServiceAccount, not its own.

Options for the server flag: drop `--namespaced`, and let applications hold their own SSO accounts
(`SSO_DELEGATE_RBAC_TO_NAMESPACE`). Rejected for now: it changes the UI for every user (the default view would list all
namespaces, which nobody may), and an application would decide itself who approves.

## Decision
1. **A gate is a namespace of its own,** owned by the platform and not watched by kagent. The application syncs its
   `WorkflowTemplate` and services into it with its own Argo CD Application. The `examples` AppProject allows
   `WorkflowTemplate`, not `Workflow`.
2. **Two admission policies per gate** (ValidatingAdmissionPolicy), for every caller, administrators included:
   * *submit* (CREATE): the one template by reference, exactly its parameters as plain strings, no other spec field, no
     status, no labels, a name of a fixed form.
   * *decide* (UPDATE): only the workflow controller and the gate's approver account. The template and the parameters
     never change.
3. **One approver account per gate,** `argo-workflows-sso-<gate>-approver` in `argo-workflows-system`, chosen by a realm
   role that only approvers have. Its Role covers this namespace: read, update and patch workflows. No create, no delete.
4. **Silence is a rejection.** The decision is a supplied output of the suspend step. Its default isn't the approving
   value. The form preselects neither answer: it starts with `choose`, which counts as a rejection too (changed
   2026-12-24; it used to preselect the rejection, see Verification).
5. **The gated step checks for itself** that the decision is an approval and that argo-server's labels name a signed-in
   person. It also makes its action happen once per request.
6. **A quota on stored workflows** bounds what a flood of requests can do to the approvers.

All platform objects of the gates are in `infrastructure/environments/kind/argo-workflows/manifests/approval-gates.yaml`.
kind only: dev and prod have no application gate yet.

## Gates of tenants (Step 1.3b)
Everything above was written by hand for one example. Now a tenant ([ADR 0014](0014-workload-tenancy-and-delivery-contract.md)) asks for a gate with the field `gate` of a
namespace in its document: the template and its parameters. The chart `platform-tenant` makes the rest, in every environment. What is different:

1. **One approver account for all gates,** `argo-workflows-sso-approver` with the realm role `approval-gate-approver` (point 3 had one per gate). argo-server gives a person
   exactly one account, so with one per gate nobody could approve at two gates. The price: an approver decides at every gate of the installation. If somebody needs to keep
   them apart, an optional field can name another approver later.
2. **The platform checks that silence is a rejection** (point 4). Until now only the example's own template did that. *submit* also looks at the `WorkflowTemplate`: a step that
   waits needs a duration, and the names and defaults of `approve-or-reject`, `choose` and `no-answer` are fixed.
3. **A third policy, *results*:** a step reports only its own result. Before, a pod of the workflow could report `approve` for the step that waits, and only the gated step's own check
   (point 5) stood in the way. Argo ends the name of a result and the name of its pod with the same number, and the API server knows the pod from its token. Point 5 stays
   good practice, as a second line.
4. **Plain parameters are plainer:** no control or invisible characters, which could show an approver another text than the one that runs.
5. **The tenant can't delete a request.** It is the record of who decided.
6. **The policies come before the rights and outlive them.** A gate that is taken out of the document loses its rights and its approver, but what makes the requests is still there. So its
   policies stay until `clean-tenant.sh` has deleted the namespace.

**What a gate can't do:** check that the template acts only after the approval. It protects from those who make requests, not from whoever writes the tenant's repo. And the
tenant's agent must not have the right to the action itself.

The gate of example 08 stays as it is, with its own role and policies, until the examples are a tenant (E.9). Then `approval-gates.yaml` goes away.

## Consequences
* For a tenant, a new gate is a pull request in the configuration repo, and a run of `deploy-argo-cd.sh`. The next point is about the gate of example 08.
* A new gate is a platform PR: a namespace, an account, a Role, two policies, a quota. The policies name the template and
  its parameters, so an application that changes those needs a platform PR too. That is intended: it changes what a
  person is asked to approve.
* An approver uses their own Keycloak account, and an administrator adds it to the approvers' group beforehand. The
  notification has the link, never credentials.
* The approvers need the link. The UI doesn't list the requests, and the application sends the notification.
* The RESUME button above the graph sends no decision, so it never approves. The approver uses the step's own button.
* A user in several groups gets one account. The approver's precedence (2) is above the admin's (1), so an Argo Workflows
  admin who becomes an approver loses the admin's view. Approvers should be separate users.
* argo-server's session holds the roles for 10 hours. Taking the role away doesn't end an open session.
* The ServiceAccount token of an approver account is a Secret in `argo-workflows-system`. Whoever can read it can write
  the labels too, and so approve under any name. The same is true of the workflow controller.
* The pods of a gate must not get more rights than they need: a `WorkflowTaskResult` can set the outputs of any step of
  the workflow. Decision 5 is the answer to that.
* The HITL hub (5.3) will replace the labels with a signed decision record. The namespace, the policies and the silent
  default stay.

## Verification (Step E.8 build, 2026-12-23, throwaway kind cluster, amd64)
The real chart with the kind values, `sso.yaml` and `approval-gates.yaml`, Keycloak in dev mode, agentgateway with a
stand-in for Substrate's issuer, and the example: 47 checks. Among them approve, reject, stop, a resume without a choice,
a timeout (2 minutes instead of 30), a forged decision, and 26 refused variants of the workflow. With the policies
removed, the forged workflow ran its gated step. Argo's archive had the decisions.

On the kind cluster (2026-12-24, arm64, Argo CD, kagent, Substrate and a real model): 52 checks, with the full 30 minutes.
The owner also decided in a browser. Two of three requests ended as rejected, because the form preselected the rejection
and he sent it unchanged. So the field is now called `approve-or-reject` and starts with `choose`. Argo's form can't do
more: it has no buttons and no required fields, and shows the request only behind a question mark. The HITL hub's page
(5.3) will.

## References
* [platforms/argo-workflows/README.md](../../platforms/argo-workflows/README.md#approval-gates-of-applications)
* [TENANTS.md](../../infrastructure/TENANTS.md#an-approval-gate): how a tenant uses a gate
* [AUTH.md §3.2](../../infrastructure/AUTH.md#32-native-oidc-with-realm-roles--argo-workflows)
* karchistrate-workloads `examples/08-approval-gate`
