# dev environment (EKS) — deployment runbook

The `dev` environment is the **EKS/cloud** sibling of `kind`. It deploys the same
product set via the same ApplicationSet GitOps pipeline, but swaps kind's local
fakes for AWS-native, enterprise patterns. **kind is untouched** — this doc and
tree only concern dev (and, by extension, prod).

## What's here (parity with kind)

Every real kind product is present (kind-only test helpers `mock-oauth` and
`deprecated` are intentionally omitted):

```
environments/dev/
├── appsets/              dev-{shared-infra,cert-manager,postgres,keycloak,kafka,substrate,kagent,agentgateway,argo-workflows,opensearch,polaris,spark,clickhouse}.yaml
├── bootstrap/values.yaml Argo CD overlay (HA, Keycloak SSO, ECR image, *.dev.example.com)
├── external-secrets/     ESO operator + shared AWS Secrets Manager ClusterSecretStore
├── cert-manager/         cert-manager + trust-manager + platform internal CA (HA)
├── postgres/             CloudNativePG operator (cluster-wide)
├── keycloak/             operator + dedicated CNPG DB + realm (two-project split)
├── kafka/                Strimzi operator + KRaft cluster (OAuth + in-cluster `internal` listener)
├── kagent/               kagent 1.0: controller + UI + oauth2-proxy + dedicated CNPG DB (+ db-setup Job) + Harness/WorkerPool
├── substrate/            Agent Substrate: control plane + atelet + pod-cert signer + bootstrap Job + CNPG DB; snapshots in S3 (Pod Identity)
├── agentgateway/         East/West AI gateway + Keycloak JWT policy + OpenAI LLM egress
├── argo-workflows/       Workflows + Events + dedicated CNPG archive DB
├── polaris/              Iceberg REST catalog (Polaris) + dedicated CNPG DB, bootstrap/config Jobs
├── spark/                Spark operator + History Server (SSO) + Spark Connect + Argo spark-submit
├── clickhouse/           ClickHouse operator (alpha), the shared cluster, backups to S3, Grafana organization
└── opensearch/           operator + shared cluster (3 managers + 3 data nodes) + Dashboards,
                          config Job, MCP server, Data Prepper, S3 snapshots
```

## How dev differs from kind

| Concern | kind | dev (EKS) |
| --- | --- | --- |
| Secrets backend | kubernetes-provider `SecretStore` over an in-cluster mock vault (seeded by scripts) | **AWS Secrets Manager** via a shared `aws-secrets-manager` **ClusterSecretStore** (EKS Pod Identity) |
| Storage | static local-path PVs pinned to workers | **gp3** EBS, dynamically provisioned (Retain for roots of trust) |
| Image registry | GHCR mirror (`ghcr.io/karchistrate/images/...`) | the setting `registry`: the same GHCR images (D64), or **ECR** (`<account>.dkr.ecr.<region>.amazonaws.com/karchistrate-dev/...`) |
| Image pull auth | kubelet `config.json` | node IAM role (`AmazonEC2ContainerRegistryReadOnly`) |
| Hostnames | `*.kind.karchistrate.test` by default (managed block in `/etc/hosts`) | `*.dev.example.com` (Route 53 records by ExternalDNS, public network load balancer) |
| Gateway certificate | Let's Encrypt, DNS-01 through Cloudflare, or a local CA | Let's Encrypt, DNS-01 through Route 53 |
| Argo CD OIDC | Let's Encrypt cert, verified; client secret from the local vault | the same; client secret from AWS SM via ESO |
| Argo Workflows SSO | local dev client secret, Let's Encrypt cert verified | client secret from AWS SM via ESO, CA-signed cert |
| Argo Workflows artifacts | none | **S3** (`karchistrate-dev-argo-workflows-artifacts`) via EKS Pod Identity |
| OpenSearch placement | one node per kind worker | dedicated tainted node group `opensearch` (Terraform), 3 dedicated cluster managers + 3 data nodes across 3 AZs, zone awareness |
| OpenSearch snapshots | none | **S3** (`karchistrate-dev-opensearch-snapshots`) via EKS Pod Identity + SM policy (daily, 14d) |
| ClickHouse backups | **S3** stand-in (RustFS), daily | **S3** (`karchistrate-dev-clickhouse-backups`, versioned) via EKS Pod Identity, daily, 2 weekly chains |
| ClickHouse → lake | static key of RustFS user `clickhouse-lake`; Iceberg with credentials vended by Polaris | role `karchistrate-dev-clickhouse-lake`, assumed by the servers; Iceberg the same |
| OpenSearch ServiceAccount-JWT issuer | in-cluster API server (+ anonymous JWKS binding) | the public **EKS OIDC issuer** (placeholder id — see below) |
| Platform PKI (cert-manager) | 1 replica each | 2 replicas + PDBs |

Because ESO uses one **ClusterSecretStore**, dev drops all the per-namespace
`SecretStore`/`ServiceAccount`/reader-`Role` plumbing kind needs — each
`ExternalSecret` references the cluster store directly.

## Prerequisites (before `deploy-argo-cd.sh dev`)

The owner's installation has its real settings (domain, account, region, registry, products) in the private repo
`karchistrate/karchistrate-configuration`, in `dev/settings.yaml`. [`settings.yaml`](settings.yaml) here is the template for such a
file, and says how to set up a private repo of your own. With a clone next to this one:
`export SETTINGS_FILE=../karchistrate-configuration/dev/settings.yaml`. It uses GHCR and `us-east-2`, so skip the ECR part of
item 2 and use its region in the commands below.

1. **Provision the substrate** (see [`terraform/README.md`](../../terraform/README.md)):
   ```bash
   scripts/aws/up.sh dev          # asks before it creates anything. It costs money from here on
   scripts/aws/node-test.sh dev
   export KUBECONFIG=~/.kube/config-eks-karchistrate-dev
   ```
   `up.sh` writes `aws.hostedZoneId`, `aws.vpcId` and `aws.oidcIssuer` into the settings file. Commit them there. To destroy it all:
   `scripts/aws/down.sh dev`.
2. **Mirror images into ECR** — push every tag the dev values reference into the
   ECR repos Terraform created (`karchistrate-dev/<image>`). (A dev/prod analog of
   `scripts/staging/mirror-images.sh`; wire an ECR target before go-live.)
   **Agent Substrate's gVisor files** go to S3 whatever the registry is, because atelet has no fallback to the internet:
   `scripts/staging/mirror-substrate-assets.sh dev`, before the substrate tier syncs. `--check` compares what is in the bucket
   with the pinned checksums. `down.sh` deletes the bucket with its files, so run it for every new cluster.
3. **Install what comes before Argo CD:**
   ```bash
   scripts/aws/deploy-prereqs.sh dev   # Gateway API, kgateway, AWS Load Balancer Controller, ExternalDNS, certificate, gateway
   ```
   Its files are in [`prereqs/`](prereqs). The `platform-gateway` gets a public network load balancer, every hostname of an
   HTTPRoute at it gets a record in Route 53, and TLS ends at kgateway, as on kind. The certificate for `*.<domain>` is from
   Let's Encrypt: cert-manager proves the domain with a TXT record, with an IAM role that may write no other record. It is
   saved in `~/.local/state/karchistrate/tls/` and used for the next cluster, because Let's Encrypt gives out only 5
   identical ones a week.
4. **Create the AWS Secrets Manager secrets** ESO reads (JSON documents), the dev replacement for kind's mock vault:
   ```bash
   scripts/bootstrap/seed-aws-secrets.sh dev           # generates what is missing, asks for your OpenAI and Claude keys
   scripts/bootstrap/seed-aws-secrets.sh dev --check   # only lists the keys
   scripts/aws/prereqs-test.sh dev                     # tests items 2 to 4 on the cluster
   ```
   It creates the keys that the ExternalSecrets of the selected products read, never changes one that exists, and never
   prints a value. It knows the products of `products: [kagent]`; for others it stops and names the keys that `kind_of()` in
   it lacks. The secrets cost $0.40 a month each (list price) and stay after `down.sh`; `down.sh --delete-secrets` deletes
   them. **Never commit their values.** All of them:

   | Secret name | JSON keys |
   | --- | --- |
   | `karchistrate-dev/keycloak` | `db-username`, `db-password`, `db-superuser-username`, `db-superuser-password`, `admin-username`, `admin-password`, `operator-client-id`, `operator-client-secret`, `argocd-oidc-client-secret` (item 5) |
   | `karchistrate-dev/kafka` | `client-secret` |
   | `karchistrate-dev/kagent` | `OPENAI_API_KEY` (also injected by agentgateway's OpenAI LLM egress), `ANTHROPIC_API_KEY` (Claude, the agents' default; only optional with `models.default: openai`), `oidc-client-secret` (the `kagent` UI SSO client), `oidc-cookie-secret`, `KAGENT_DB_OWNER_PASSWORD` + `KAGENT_DB_READWRITE_PASSWORD` (kagent 1.0 DB logins; `openssl rand -hex 32`) |
   | `karchistrate-dev/substrate` | `SUBSTRATE_DB_OWNER_PASSWORD`, `SUBSTRATE_DB_READWRITE_PASSWORD` (`openssl rand -hex 32`; hex keeps the connection URLs valid). Substrate's CA pools / JWT keys are generated in-cluster, and its S3 bucket uses Pod Identity — nothing else to store |
   | `karchistrate-dev/agentgateway` | `client-secret`, `ui-oidc-client-secret` (UI SSO — feeds both the `agentgateway-ui` Keycloak client and the oauth2-proxy), `ui-cookie-secret` (16/24/32 bytes) |
   | `karchistrate-dev/argo-workflows` | `oidc-client-secret` (Argo Workflows UI SSO — feeds both the Keycloak client and `argo-server-sso`), `webhook-token` (bearer token for the public Argo Events webhook) |
   | `karchistrate-dev/opensearch` | `admin-password`, `kibanaserver-password` (security-plugin policy: upper, lower, digit, special, ≥ 8), `dashboards-oidc-client-secret`, `dashboards-cookie-password` (≥ 32 chars), `llm-gateway-api-key` (OpenSearch → agentgateway LLM egress), `data-prepper-oidc-client-secret` (Data Prepper's Kafka SASL/PLAIN password = its Keycloak client secret) |
   | `karchistrate-dev/polaris` | `root-client-secret` (Polaris root principal, realm POLARIS), `token-broker-private.pem` + `token-broker-public.pem` (RSA pair signing Polaris tokens — PEM with newlines; generate with `openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048`) |
   | `karchistrate-dev/spark` | `spark-oidc-client-secret` (Keycloak `spark` client = Polaris credential + Kafka SASL password), `spark-history-oidc-client-secret`, `spark-history-cookie-secret` (16/24/32 bytes) |
   | `karchistrate-dev/jaeger` | `oidc-client-secret` (Keycloak `jaeger` client — feeds both the client and `jaeger-oauth2-proxy`), `cookie-secret` (oauth2-proxy, 16/24/32 bytes) |
   | `karchistrate-dev/agentregistry` | `oidc-client-secret` (Keycloak `agentregistry` client — feeds both the client and `agentregistry-oauth2-proxy`), `cookie-secret` (oauth2-proxy, 16/24/32 bytes) |

5. **Argo CD OIDC client secret:** nothing to do. It is the key `argocd-oidc-client-secret` of `karchistrate-dev/keycloak`.
   External Secrets writes it to `argocd/argocd-oidc-client`, which Argo CD reads, and to `keycloak/keycloak-realm-seed`,
   which the realm import takes it from.
6. **Argo Workflows SSO + artifacts.** The UI logs in via the product-owned
   `argo-workflows` Keycloak client (`argo-workflows/manifests/keycloak-client.yaml`)
   at `https://workflows.dev.example.com/argo-workflows`; admins need the
   `argo-workflows-admin` realm role (group `argo-workflows-admins`, created by
   the realm import — add it by hand if the realm already existed, see
   [platforms/argo-workflows/README.md](../../../platforms/argo-workflows/README.md#sso-keycloak-oidc)).
   Artifacts go to the S3 bucket `karchistrate-dev-argo-workflows-artifacts`, created
   by Terraform together with the Pod Identity roles for the `argo-workflows`
   (read/write) and `argo-workflows-server` (read) ServiceAccounts.
7. **OpenSearch on EKS.** Terraform creates the dedicated `opensearch` node group
   (label `workload=opensearch`, taint `dedicated=opensearch:NoSchedule`, AL2023 ⇒
   `vm.max_map_count=524288`), the snapshot bucket `karchistrate-dev-opensearch-snapshots`
   and its Pod Identity role for `opensearch/opensearch`. The issuer in
   `opensearch/manifests/security/securityconfig.yaml` is the setting
   `aws.oidcIssuer`, which `scripts/aws/up.sh` writes. kagent agents reach the
   OpenSearch MCP routes with their own Substrate Actor JWTs (no Keycloak
   service-account grant). Tier sync order doesn't matter: OpenSearch fetches
   substrate's keys lazily through agentgateway.
   Details:
   [platforms/opensearch/README.md §11](../../../platforms/opensearch/README.md#11-deploy-dev--prod-on-eks).
8. **Argo Events webhook security.** `https://events.dev.example.com/trigger` is
   publicly reachable; the `webhook` EventSource rejects requests without
   `Authorization: Bearer <webhook-token>`. Generate a strong random token
   (`openssl rand -hex 32`), store it only in `karchistrate-dev/argo-workflows`, share
   it only with callers that must trigger workflows, and rotate it if leaked.
   Without the key the EventSource stays unhealthy and networking never syncs. See
   [platforms/argo-workflows/README.md](../../../platforms/argo-workflows/README.md#webhook-eventsource--security).

## Deploy

```bash
scripts/bootstrap/deploy-argo-cd.sh dev
```

This installs Argo CD via the bootstrap chart (settings `environments/dev/settings.yaml`,
overlay `environments/dev/bootstrap/values.yaml`). Its root Application deploys the static
ApplicationSets. From there it is pure GitOps: merge, and it is deployed. Every product by
default; `applicationSets.products: [kagent]` next to the settings deploys only kagent and
what it needs. The script takes only files that are committed, here or in a private repo
(`SETTINGS_FILE=<file>`), and `--check` compares the cluster with them. Branch-test with
`ARGOCD_TARGET_REVISION=<branch>` exactly as on kind (see
[`UPGRADING.md`](../../UPGRADING.md)).

Then, with the same `SETTINGS_FILE` and `KUBECONFIG`:

```bash
kubectl -n argocd get applications                 # until all are Synced and Healthy: about 25 minutes for `products: [kagent]`
scripts/bootstrap/retry-root-sync.sh dev           # only if a product is stuck and its fix is in Git
scripts/bootstrap/sync-keycloak-realm.sh dev       # what the realm needs from the products' clients
scripts/aws/platform-test.sh dev                   # applications, certificates, sign-in, and an agent in a sandbox
scripts/keycloak/user.sh create dev                # your user: the realm has none
```

**What ran on EKS:** `products: [kagent]` and everything it needs, once, on 2026-12-30
([handoff](../../../docs/roadmap/handoffs/1.0d4.md)). The other tiers never did: agentregistry, argo-workflows, clickhouse, jaeger,
kafka, monitoring, opensearch, polaris and spark. Expect to fix something in each.

## Still placeholder (wire before go-live)

- **Agent Substrate / kagent 1.0**: the bucket names (TBD,
  [platforms/substrate/TODO.md](../../../platforms/substrate/TODO.md)) — assets
  `karchistrate-dev-substrate-assets` in `substrate/substrate-values.yaml`
  (`gvisorAssets.baseURL`) ← Terraform output `substrate_assets_bucket`, and the
  snapshot bucket `karchistrate-dev-substrate-snapshots` in `substrate/substrate-values.yaml` (`ateApi.snapshotLocation`) and
  `kagent/manifests/runtime/harness.yaml` (`snapshotPolicy.location`) ← Terraform
  output `substrate_snapshots_bucket` (Pod Identity roles `substrate_api` /
  `substrate_atelet` are associated automatically). The cluster must run
  Kubernetes **>= 1.37** (Terraform `kubernetes_version`; upgrade one minor at a
  time). The substrate tier must be Healthy before kagent's controller starts.
  After the first sync of the Keycloak clients run
  `scripts/bootstrap/sync-keycloak-realm.sh dev` (enables the `substrate`
  device grant), then grant operators substrate access as the break-glass
  `ate-system/substrate-admin` (platforms/substrate/README.md §4).

- **Spark/Polaris**: `storageConfigInfo.roleArn` in `polaris/manifests/config/files/polaris.json`
  ← Terraform output `polaris_catalog_role_arn`; bucket `karchistrate-dev-spark-lakehouse`
  in `spark/manifests/argo-workflows/defaults.json`, `history-server.yaml`,
  `spark-connect/server.yaml` and `polaris.json` ← output `spark_lakehouse_bucket`.
  After the first sync of the Keycloak clients run
  `scripts/bootstrap/sync-keycloak-realm.sh dev` (grants `spark` its Polaris role,
  enables the `spark-connect` device grant). Their dashboards and monitors ship
  with each tier (wave-4 `monitoring` elements) into the in-cluster Grafana.

- **Monitoring** ([platforms/monitoring](../../../platforms/monitoring/README.md)):
  seed AWS SM `karchistrate-dev/monitoring` (`grafana-oidc-client-secret`,
  `grafana-admin-password`), route `grafana.dev.example.com`, and keep Terraform
  `enable_managed_prometheus` / `enable_managed_grafana` = `false` (the
  in-cluster stack replaces AMP/AMG; Alertmanager publishes to the SNS topic via
  the `karchistrate-dev-alertmanager` Pod Identity role). After the first sync of
  the Keycloak client run `scripts/bootstrap/sync-keycloak-realm.sh dev` on an
  existing realm (grafana-* roles/groups).

- **Jaeger** ([platforms/jaeger](../../../platforms/jaeger/README.md)): seed AWS
  SM `karchistrate-dev/jaeger`, route `jaeger.dev.example.com` (listener certificate +
  Route53), mirror `jaeger:2.23.0` into ECR (Terraform creates the repo), and
  deploy it with opensearch and cert-manager, which its `requires` names (traces
  are stored in the shared OpenSearch with mTLS identities; the collector exits
  if OpenSearch is unreachable). Run `scripts/bootstrap/sync-keycloak-realm.sh
  dev` on an existing realm (`jaeger-viewer` / `jaeger-users`). Sampling is 10%
  at the trace roots (kgateway, agentgateway, substrate); retention 7 days (ISM
  `platform-jaeger-retention`).

- **Agent Registry** ([platforms/agentregistry](../../../platforms/agentregistry/README.md)):
  seed AWS SM `karchistrate-dev/agentregistry`, route `agentregistry.dev.example.com`
  (listener certificate + Route53), mirror `agentregistry-server:v0.4.0` into
  ECR (Terraform creates the repo), and deploy it with agentgateway, which its
  `requires` names (the UI's `/v0` API calls are served through agentgateway). Run
  `scripts/bootstrap/sync-keycloak-realm.sh dev` on an existing realm
  (`agentregistry-user`/`-publisher`, `agentregistry-users`/`-admins`, and the
  `agentregistry-cli` device grant). No backups are configured for
  `agentregistry-db` yet (same as the other dev/prod CNPG databases).

- `*.dev.example.com` → your real domain; the ECR account id `111122223333` →
  your account; `us-east-1` → your region (also `s3.client.default.region` in
  `opensearch/cluster-values.yaml`).
- **OpenSearch metrics are not scraped**: its REST port needs authentication; the
  in-cluster Prometheus exists now, a client-cert ServiceMonitor is still to do
  (see [platforms/opensearch/README.md §2](../../../platforms/opensearch/README.md)).
  cert-manager's metrics are scraped by the monitoring tier's ServiceMonitor.
- **Argo Workflows / Argo Events `ServiceMonitor`s are off** (`controller.metrics.serviceMonitor.enabled`
  in `argo-workflows/argo-events-values.yaml`; `controller.serviceMonitor.enabled` in
  `argo-workflows-values.yaml`). The Prometheus Operator CRDs now come from the monitoring
  tier, so they can be turned on (label them `release: kube-prometheus-stack`). See
  [terraform/TODO.md](../../terraform/TODO.md).
