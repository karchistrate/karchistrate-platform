# The tests of the tenants' policies

Each file has the cases of one policy (`infrastructure/charts/platform-tenant/templates/_policies*.tpl`). The three
dummy tenants are in `tenants/`. `scripts/staging/test-policies.py` runs them in two ways:

* `cli`: with the kyverno CLI, in CI. It treats every request as a creation, so it runs only those.
* `live`: on a kind cluster with only the CRDs, also changes and deletions.

A case:

```yaml
- case: what is tried
  as: acme                 # a tenant's deployer; or pod:<namespace>, step:<namespace>/<name of a pod>, admin, break-glass, or the full name of an account
  operation: create        # or update, delete, or deletecollection with its path. Default: create
  old: {...}               # for update and delete: what is there before. An administrator creates it, or `by`
  object: {...}
  refused: part of the sentence    # without it, the case has to be allowed
  live: true               # only live
```
