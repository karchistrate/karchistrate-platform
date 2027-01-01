# cert-manager platform

The platform's **PKI service**: CNCF **cert-manager** (X.509 certificate
controller) + **trust-manager** (CA-bundle distribution), delivered as its own
Argo CD-managed product (`<env>-cert-manager` ApplicationSet: kind, dev, prod). It issues every
internal TLS certificate from one **platform internal CA** and publishes that CA
to the namespaces that need to trust it.

> TL;DR
> - Its **own product/tier** (not folded into shared-infra or opensearch), because
>   it is a cluster-wide dependency any product may consume.
> - One root of trust: `ClusterIssuer platform-internal-ca`.
> - One way to trust it: label your namespace `platform.karchistrate.dev/trust-bundle: "true"`
>   and mount ConfigMap `platform-ca-bundle` (key `ca.crt`).
> - First consumer: **OpenSearch** (operator webhook, node HTTP/transport certs,
>   admin + client certs). See [platforms/opensearch](../opensearch/README.md).

## Capabilities

Legend: ✅ implemented · 🧪 verified on a throwaway kind cluster · 📦 delivered
(GitOps tree rendered/validated offline), not yet run on EKS · 🟡 partial ·
⏸ deferred · ⏳ planned.

| Capability | kind | dev | prod | Notes |
|---|---|---|---|---|
| cert-manager v1.21.3 (controller, webhook, cainjector), CRDs kept on uninstall | 🧪 | 📦 | 📦 | dev/prod: 2 replicas each + PDBs, zone spread, ECR images |
| trust-manager v0.25.0 (no public-CA default package) | 🧪 | 📦 | 📦 | dev/prod: 2 replicas + PDB |
| Platform internal CA (`platform-internal-ca`, ECDSA P-256, 10y) | 🧪 | 📦 | 📦 | in-cluster self-signed root (internal trust domain) |
| CA bundle distribution (`Bundle platform-ca-bundle`) | 🧪 | 📦 | 📦 | synced to labelled namespaces |
| Argo CD health for `Bundle` (Lua) | ✅ | ✅ | ✅ | Certificates/Issuers use Argo CD built-ins |
| ACME (Let's Encrypt) DNS-01 for the public gateway cert | ✅ | ✅ | ⏸ | script-applied. kind: Cloudflare ([public-tls.yaml](../../kind/scripts/public-tls.yaml)); dev: Route 53 ([public-tls.yaml](../../infrastructure/environments/dev/prereqs/public-tls.yaml), `scripts/aws/deploy-prereqs.sh`); prod: the same, not set up yet |
| **Deferred**: CA private key in an external KMS/Vault issuer (e.g. AWS Private CA issuer) | ⏸ | ⏸ | ⏸ | prod hardening |
| Metrics scraping | ✅ | 📦 | 📦 | the monitoring tier owns the `cert-manager` ServiceMonitor (`<env>/monitoring/manifests/servicemonitors.yaml`, HTTP :9402, no auth) — cert-manager syncs before the Prometheus Operator CRDs exist, so its chart ServiceMonitor stays off |

## Architecture

| Wave | Element | Contents |
|---|---|---|
| -2 | `prereq` | namespace `cert-manager` + Argo CD namespaced RBAC |
| 0 | `cert-manager` | vendored `charts/cert-manager` (CRDs via `crds.enabled`, `crds.keep`), leader election in `cert-manager` (not `kube-system`, which is no AppProject destination) |
| 1 | `trust-manager` | vendored `charts/trust-manager`; its webhook cert comes from cert-manager, hence after it |
| 2 | `pki` | selfSigned `Issuer` → root `Certificate platform-internal-ca` → `ClusterIssuer platform-internal-ca` → `Bundle platform-ca-bundle` (in-app sync waves 0→3) |

Bootstrap ClusterRole additions: `cert-manager.io/clusterissuers`,
`trust.cert-manager.io/bundles` (cluster-scoped CRs).

Images (`infrastructure/images/cert-manager/images.yaml`, mirrored to GHCR for
kind and to ECR `karchistrate-<env>/<image>` for dev/prod): controller, webhook,
cainjector, startupapicheck, acmesolver (referenced by flag only), trust-manager.

### dev / prod (EKS) deltas

Same four waves and the same PKI chain (`dev-cert-manager` / `prod-cert-manager`
ApplicationSets). Following the
[ADDING-A-PRODUCT dev/prod transforms](../../infrastructure/ADDING-A-PRODUCT.md#adding-a-product-to-devprod-eks--environment-transforms):
ECR images (node IAM role pull auth, no `imagePullSecrets`); HA — 2 replicas of
controller/webhook/cainjector/trust-manager with PodDisruptionBudgets
(`minAvailable: 1`) and a soft zone spread; root CN `karchistrate-<env>-platform-internal-ca`.
For the gateway's Let's Encrypt certificate it has a Pod Identity role that may only write the TXT record
`_acme-challenge.<domain>`. `scripts/aws/deploy-prereqs.sh` installs cert-manager before Argo CD does, from the same chart and
values and with Argo CD's field manager, so Argo CD takes it over. The root stays an in-cluster self-signed CA (an
internal trust domain; public hostnames use the Let's Encrypt certificate at the
gateway); back up Secret `platform-internal-ca` (losing it re-issues every leaf),
or swap the ClusterIssuer for an AWS Private CA issuer later (deferred row above).

## Using it from a product

```yaml
apiVersion: cert-manager.io/v1
kind: Certificate
metadata: { name: myapp-server, namespace: myapp }
spec:
  secretName: myapp-server-tls          # tls.crt, tls.key, ca.crt
  dnsNames: [myapp.myapp.svc, myapp.myapp.svc.cluster.local]
  duration: 2160h
  renewBefore: 720h
  privateKey: { algorithm: RSA, size: 2048, encoding: PKCS8, rotationPolicy: Always }
  usages: [digital signature, key encipherment, server auth]
  issuerRef: { group: cert-manager.io, kind: ClusterIssuer, name: platform-internal-ca }
```

- Put Certificates at **wave 0** of your ApplicationSet so RollingSync gates the
  workload on `Ready` (Argo CD built-in health).
- Clients: label the namespace `platform.karchistrate.dev/trust-bundle: "true"` and mount
  ConfigMap `platform-ca-bundle`.
- Kafka's brokers have their own CA, from Strimzi. Its bundle is `kafka-ca-bundle`, for namespaces with the label
  `access.platform.karchistrate.dev/kafka: "true"` ([platforms/strimzi-kafka](../strimzi-kafka/README.md)). trust-manager writes only
  ConfigMaps in dev and prod: for Secrets it would have to read all Secrets of the cluster.
- Java/OpenSearch need **PKCS#8** keys (`encoding: PKCS8`).
- A consumer names `cert-manager` in its ApplicationSet's `requires` (cross-tier prerequisite).

## CA rotation

The root (`platform-internal-ca`, 10y, renew 1y before expiry, `rotationPolicy:
Never` so the key is stable across renewals) re-signs nothing by itself. To rotate
the root key: (1) add the NEW CA to the Bundle sources alongside the old one, wait
until every consumer has reloaded the bundle; (2) delete Secret
`platform-internal-ca` (cert-manager re-issues the root); (3) `cmctl renew --all -A`
for leaf certs; (4) drop the old CA from the Bundle.

## Operations / gotchas

- First sync race: the trust-manager webhook may refuse the `Bundle` for a few
  seconds until its serving cert exists — Argo CD sync retry absorbs it (seen in
  testing).
- Upgrades: see [UPGRADING.md](../../infrastructure/UPGRADING.md) "Special case —
  cert-manager". CRDs are templated by the chart (`crds.enabled`), so a chart bump
  upgrades them; read the release notes for API removals first.
- `cmctl` (optional CLI) helps: `cmctl status certificate -n <ns> <name>`,
  `cmctl renew`.

## Layout

```
infrastructure/charts/{cert-manager,trust-manager}/           # vendored
infrastructure/images/cert-manager/images.yaml
infrastructure/environments/<env>/appsets/<env>-cert-manager.yaml   # env = kind | dev | prod
infrastructure/environments/<env>/cert-manager/
  cert-manager-values.yaml  trust-manager-values.yaml
  manifests/prereq/{namespaces,argocd-rbac}.yaml
  manifests/pki/platform-pki.yaml
```
