# RustFS — kind S3 stand-in

The platform-shared **S3-compatible object store for kind**:
[RustFS](https://github.com/rustfs/rustfs) `1.0.7` (Apache-2.0, official chart
`rustfs/rustfs` `1.0.7`), delivered as the `kind-rustfs` ApplicationSet. Every
product that uses **AWS S3 in dev/prod** uses RustFS on kind with the **same
client configuration**. Only the endpoint, path-style addressing, the private
CA and the credential source differ. dev and prod have **no rustfs tier**:
they use real S3 buckets (Terraform `modules/platform`) with EKS Pod Identity.

> TL;DR of the decisions:
> - **Standalone, one drive, host-backed, never wiped.** One pod on worker3,
>   with a static Retain local PV on `local_mount/rustfs-data`. Each bucket is
>   a plain host directory. `kind/scripts/deploy-kind-argocd.sh` does **not**
>   wipe it, because it holds what must outlive the cluster (database backups).
>   Delete it by hand to start empty.
> - **HTTPS only, like S3.** The server certificate comes from cert-manager
>   (`platform-internal-ca`). Clients verify it with the trust-manager bundle
>   `platform-ca-bundle` (ConfigMap, or a Secret of the same name).
> - **Root keys = the AWS account root user.** They come from ESO
>   (`rustfs-root-credentials`) and are used only by the server and the
>   `rustfs-iam` Job.
> - **Workload identity = STS web identity, the kind analog of IRSA.** RustFS
>   trusts this cluster's ServiceAccount issuer (hidden OIDC provider `k8s`).
>   A built-in Kubernetes **MutatingAdmissionPolicy**
>   ([web-identity.yaml](../../infrastructure/environments/kind/rustfs/manifests/prereq/web-identity.yaml))
>   plays the role of the EKS Pod Identity webhook. For each ServiceAccount
>   opted in through ConfigMap `rustfs-web-identity`, it injects a projected
>   token (audience `rustfs-sts`), the AWS SDK settings and the platform CA into
>   every container. The SDK's default chain then calls
>   `AssumeRoleWithWebIdentity` on the S3 endpoint for 1h credentials. Product
>   charts stay values-only: no chart patches. RustFS maps the token's `sub`
>   (`system:serviceaccount:<ns>:<sa>`) to the policy of that exact name. A
>   token for any other audience, or for an unmapped ServiceAccount, is
>   rejected. No keys exist.
> - **Static IAM users only where STS cannot work.** Polaris needs `AssumeRole`
>   to vend table-scoped credentials, and RustFS allows that only for permanent
>   users. ClickHouse's S3 client ignores a custom STS address (two users: backups,
>   lake). These are the only static users. For the two models explained, see
>   [AUTH.md §4.12](../../infrastructure/AUTH.md#412-workloads--object-storage--static-keys-vs-web-identity).
>   Each gets a least-privilege user, with its key in its own vault Secret
>   `rustfs-iam-<user>-local-vault`. The consumer's ESO identity may `get`
>   exactly that Secret
>   ([consumer-access.yaml](../../infrastructure/environments/kind/rustfs/manifests/consumer-access.yaml)).
> - **IAM as code.**
>   [iam.yaml](../../infrastructure/environments/kind/rustfs/manifests/iam.yaml)
>   `grants.txt` lists one principal per line (`sa:<ns>:<sa>` or `user:<name>`)
>   with its bucket, optional key prefixes, and `rw` or `rd` access. A
>   PostSync Job generates and applies the policies.
> - **Console = Keycloak SSO** at `https://rustfs.kind.karchistrate.test`. Realm roles
>   `rustfs-admin` and `rustfs-viewer` map to RustFS policies of the same name
>   through the `microprofile-jwt` `groups` claim
>   ([platforms/keycloak](../keycloak/README.md#rustfs-console-sso-product-owned-client-kind-only)).
>   RustFS gives credentials only for a token with its own audience, `rustfs`, and no other
>   ([ADR 0020](../../docs/adr/0020-tokens-only-for-their-service.md)).
> - **Network: default-deny.** The S3 API (`:9000`) is reachable only from the
>   platform's consumer namespaces and those with the label
>   `access.platform.karchistrate.dev/buckets: "true"`; the console (`:9001`) only through kgateway.

## Endpoint

| | |
|---|---|
| S3 API (in-cluster only) | `https://rustfs-svc.rustfs.svc.cluster.local:9000` |
| CA | `platform-ca-bundle` (`ca.crt`) in namespaces labelled `platform.karchistrate.dev/trust-bundle: "true"` |
| Addressing | path-style |
| Region | `us-east-1` |
| Console | `https://rustfs.kind.karchistrate.test` (Keycloak SSO) |

## Consumers

| Principal | Bucket (prefixes) | Consumer | dev/prod equivalent |
|---|---|---|---|
| `sa:<ns>:<cluster>` ×6 | `cnpg-<cluster>` | CNPG Barman Cloud backups of `keycloak-db`, `kagent-db`, `grafana-db`, `polaris-db`, `substrate-db`, `agentregistry-db` (injected by the policy into the Barman Cloud sidecar) | (not wired yet: S3 bucket + Pod Identity per cluster) |
| `sa:ate-system:ate-api-server`, `sa:ate-system:atelet` | `ate-snapshots` | Agent Substrate snapshots (injected by the policy) | `karchistrate-<env>-substrate-snapshots`, Pod Identity |
| `sa:opensearch:opensearch` | `opensearch-snapshots` | OpenSearch repository `platform-s3` (repository-s3 IRSA settings) | `karchistrate-<env>-opensearch-snapshots`, Pod Identity |
| `sa:spark:spark` | `lakehouse` | Spark drivers + executors: Delta, event logs, checkpoints (S3A) | `karchistrate-<env>-spark-lakehouse`, Pod Identity |
| `sa:spark:spark-history-server` | `lakehouse` (`spark-events/`, read + delete) | Spark History Server | same, Pod Identity |
| `user:polaris` | `lakehouse` | Polaris: Iceberg metadata + vended table-scoped credentials (`AssumeRole` + session policy) | Polaris pod role → catalog role |
| `user:clickhouse-backup` | `clickhouse-backups` | ClickHouse servers (native backups) and the CronJob that expires them ([platforms/clickhouse §10](../clickhouse/README.md#10-backups-and-restore)) | `karchistrate-<env>-clickhouse-backups`, Pod Identity |
| `user:clickhouse-lake` | `lakehouse` (`delta/`, read-only) | ClickHouse `s3()` ([platforms/clickhouse §13](../clickhouse/README.md#13-query-the-data-lake)). Iceberg tables aren't included: they go through Polaris | `karchistrate-<env>-spark-lakehouse`, a role that the servers' Pod Identity role assumes |
| `sa:argo-workflows-system:argo-workflows` | `argo-workflows-artifacts` | Argo Workflows pods (`init`/`wait` executors): artifacts + archived logs | `karchistrate-<env>-argo-workflows-artifacts`, Pod Identity (workflow role) |
| `sa:argo-workflows-system:argo-workflows-server` | `argo-workflows-artifacts` (read-only) | Argo Server: UI artifact + archived-log reads | same, Pod Identity (server role, read-only) |
| `sa:ex-11-kafka-markets:{lake-sink,spark,kafka-console}` | `ex-11-kafka-markets` | Application namespace ([ADR 0010](../../docs/adr/0010-data-plane-grants-for-application-namespaces.md)): the workloads Kafka lab. The opt-in is here, the network access a label on its namespace; the bucket and policies are created and deleted by the example (`examples/_lib/rustfs.sh`), not `grants.txt` | (examples are kind-only) |

## Database backups and restore

Every app-owned CNPG cluster archives WAL continuously and takes a base backup
at creation and daily, through the Barman Cloud plugin, to its own bucket.
`scripts/bootstrap/cnpg-backups.sh` gives each cluster lifetime its own archive
folder (`<cluster>-<UTC timestamp>`), restores clusters on bootstrap, and
restores on command. See
[platforms/postgres](../postgres/README.md#backups-and-restore-kind).

## Onboarding a consumer

**A tenant** needs nothing of this: its buckets and who may use them are in its document
([TENANTS.md](../../infrastructure/TENANTS.md#data)). The Job `tenant-<tenant>-buckets` makes the buckets and the policies, and takes a policy away again. The chart
writes the tenant's own ConfigMap for the web identity. Its policies have the `Sid` `tenant-<tenant>`; `iam.yaml` doesn't touch them.

For a product or an application of the platform, prefer web identity:

1. Add `sa:<namespace>:<serviceaccount> <bucket> <prefixes|*> <rw|rd|ro>` to
   `grants.txt` in `manifests/iam.yaml`, and the namespace of a product to the allow-list in
   `manifests/networking.yaml`. The namespace of an application gets the label
   `access.platform.karchistrate.dev/buckets: "true"` instead, and that of a tenant has it from `buckets` in its document.
2. Opt the ServiceAccount in: add key `<namespace>_<serviceaccount>` to
   ConfigMap `rustfs-web-identity` in `manifests/prereq/web-identity.yaml`.
   That is the cluster side, like annotating a ServiceAccount for IRSA.
   Nothing changes in the product's chart. The policy injects into every
   container, never overriding what the pod already sets:
   - `AWS_WEB_IDENTITY_TOKEN_FILE=/var/run/secrets/rustfs/token`
   - `AWS_ROLE_ARN` (any value satisfies the SDK; RustFS authorizes by `sub`)
   - `AWS_ENDPOINT_URL_STS`, `AWS_REGION`, `AWS_DEFAULT_REGION`
   - `AWS_CA_BUNDLE=/etc/rustfs-ca/ca.crt`
3. Label the namespace `platform.karchistrate.dev/trust-bundle: "true"` (the CA). Java
   clients ignore `AWS_CA_BUNDLE`: point `-Djavax.net.ssl.trustStore` at
   `/etc/rustfs-ca/truststore.jks` (password `changeit`) or your own mount of
   it. Configure the S3 client exactly as for AWS, plus the endpoint and
   path-style access.
4. Pods admitted before the policy existed have no injection; recreate them.

Static key (only if the client cannot use STS web identity):

1. Add `user:<name> ...` to `grants.txt` and the user to `IAM_USERS` in
   [deploy-rustfs.sh](../../scripts/bootstrap/deploy-rustfs.sh).
2. Add the vault Secret `rustfs-iam-<name>-local-vault` to the
   `rustfs-iam-users` ExternalSecret and the reader Role in
   `manifests/external-secrets.yaml`.
3. Grant the consumer's ESO identity in `manifests/consumer-access.yaml`.
4. Ship `<tier>/manifests/rustfs-credentials.yaml`: ServiceAccount
   `external-secrets-rustfs`, SecretStore `rustfs-iam`, and an ExternalSecret
   (access key = the user name).

## Operations

```bash
# (Re)seed the vault Secrets (root keys, console client secret, IAM users).
scripts/bootstrap/deploy-rustfs.sh kind

# Ad-hoc admin with the rc CLI and the root keys (the pod label passes the
# NetworkPolicy).
kubectl -n rustfs run rc --rm -it --restart=Never --image=ghcr.io/karchistrate/images/rc:v0.1.38 \
  --labels=app=rustfs-iam --env=HOME=/tmp --command -- sh
#   rc alias set root https://rustfs-svc.rustfs.svc.cluster.local:9000 <root-access-key> <root-secret-key> --insecure
#   rc admin user list root
```

The vault Secrets survive a kind recreate (`scripts/bootstrap/local-vaults.sh`).
Even with fresh keys the persisted data stays usable: RustFS reads its root
keys from the environment, and the `rustfs-iam` Job re-sets every user's secret
key from the vault on its next sync.

## Not verified live (check on first deploy)

Verified on a throwaway kind v1.37 cluster with the real kind API-server flag,
the vendored chart and `rustfs-values.yaml`:
- RustFS discovers the Kubernetes ServiceAccount issuer;
- the MutatingAdmissionPolicy injects into containers and restartable init
  containers (sidecars), keeps pod-set values, and leaves pods that aren't
  opted in untouched;
- a stock AWS CLI pod, with only the injected settings, writes and lists its
  own bucket, is denied another bucket, and a pod that isn't opted in gets no
  credentials.

Verified in Docker: prefix-scoped grants, audience rejection, Polaris-style
`AssumeRole` with a session policy, and the `rustfs-iam` Job.

Check on the first deploy:
- the Java SDK (Spark S3A, OpenSearch) and the Go SDK (Substrate) using
  `AWS_ENDPOINT_URL_STS` / `AWS_CA_BUNDLE`;
- the Barman sidecar in CNPG instance and recovery pods;
- Polaris vending end to end with Spark;
- console SSO: RustFS trust for `https://iam.kind.karchistrate.test`, the OIDC round trip and
  the kgateway `BackendTLSPolicy`.
