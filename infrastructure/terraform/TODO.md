# AWS / EKS setup TODOs

Personal checklist for standing up `dev` / `prod` on AWS. The step-by-step runbook
is [environments/dev/README.md](../environments/dev/README.md), and the scripts are in `scripts/aws/`; this file tracks
what is still **placeholder, unverified, or not built yet**.

## 1. AWS prerequisites (one-time, before any `terraform apply`)

### Accounts and identity

- [ ] AWS Organizations with separate **dev** and **prod** member accounts (management account
      holds billing only; no workloads).
- [ ] Root user of every account: MFA on, no access keys, contact/security emails set.
- [x] Enable **IAM Identity Center** (done for dev in 1.0d1, in `us-east-2`; Amazon Managed Grafana `AWS_SSO` auth needs it only if
      `enable_managed_grafana = true`; the default in-cluster Grafana signs in with Keycloak).
- [ ] Identity Center groups + permission sets: e.g. `PlatformAdmin`, `ReadOnly` (and, only with
      AMG, Grafana groups whose IDs go in `grafana_role_group_ids`; the in-cluster Grafana uses the
      Keycloak groups `grafana-admins` / `grafana-editors` / `grafana-viewers`).
- [x] Human access via `aws configure sso` (no long-lived IAM user keys). dev: profile `karchistrate-dev`, permission set
      `AdministratorAccess`.
- [ ] Check org **SCPs** do not block the region or services used (EKS, EC2, IAM, ECR, S3, KMS,
      APS/Prometheus, Grafana, SNS, Secrets Manager, CloudWatch Logs).

### Cluster access (EKS access entries)

- [x] The role that runs Terraform becomes cluster admin through an explicit access entry (`admin_role_arns`, 1.0d2). EKS gives the
      creator no access by itself.
- [ ] If CI applies, name both roles in `admin_role_arns`: the people's `PlatformAdmin` role and CI's.

### CI/CD (GitHub → AWS)

- [ ] IAM OIDC identity provider for `token.actions.githubusercontent.com` in each account.
- [ ] Terraform CI role trusting that provider (scoped to this repo + `main`/environments); set repo
      variable `AWS_TERRAFORM_ROLE_ARN`. It needs rights for EKS, EC2/VPC, IAM, ECR, S3, KMS, APS,
      Grafana, SNS, Logs, DynamoDB (state lock) and `sso:*` read/association calls used by AMG.
- [ ] Separate image-mirror CI role with ECR push to `karchistrate-<env>/*` (for mirroring into ECR).
- [ ] GitHub Environments `dev` / `prod` with required reviewers (gates `terraform-apply.yml`).
- [ ] If the repo is private: an Argo CD repository credential (GitHub App or deploy key) stored in
      Secrets Manager, not Git.

### Terraform state and tooling

- [x] Remote state in `us-east-2`: `scripts/aws/up.sh` creates the bucket on its first run (1.0d2).
- [x] Provider lock files for Linux and macOS are committed (1.0d2).
- [x] Local tools: AWS CLI v2, Terraform >= 1.11, helm, yq.
- [x] kubectl within one minor version of the cluster (1.36 to 1.38): the workstation has 1.38. `KUBECTL=<file>` names another one.

### Service quotas (request increases early — approval can take days)

- [ ] **EC2 On-Demand Standard vCPUs** (dev: 32 granted in `us-east-2` on 2026-12-30; prod is open): new accounts are often low. Need ≥ 24 (dev max 6× m6i.large)
      and ≥ 36 (prod max 9× m6i.xlarge), plus headroom for rolling node upgrades. The quota covers
      the memory-optimised OpenSearch group too (R family is "Standard"): + 6 vCPU dev (3× r6i.large),
      + 12–24 vCPU prod (3–6× r6i.xlarge).
- [ ] **Spot** Standard vCPUs have a quota of their own, still 5 in dev: one executor node of the `spark` group. Request more before Spark runs there.
- [ ] (dev: `m7g`, `m8g`, `r7g` and `r8g.large` are in all three AZs of `us-east-2`, checked on 2026-12-30.) Confirm `r6i.large` / `r6i.xlarge` are offered in **all three AZs** of the region (the
      `opensearch` node group must have a node per AZ; EBS volumes are AZ-bound).
- [ ] **Elastic IPs** (default 5/region): dev uses 1 NAT EIP, prod 3.
- [ ] VPCs per region (5), NAT gateways per AZ (5) — fine unless other stacks share the account.
- [ ] AMP managed scrapers (10/region/account) — fine for one cluster per account (only with
      `enable_managed_prometheus = true`).

### DNS and TLS

- [ ] (dev: done on 2026-12-30. `dev.karchistrate.dev` is a public zone, delegated from Cloudflare.) Register or choose the domain; create the Route53 public hosted zone(s) (e.g. `dev.<domain>`
      delegated from `<domain>`) and update NS records at the registrar.
- [ ] ACM certificates (DNS-validated) or a cert-manager ClusterIssuer for the gateway hostnames.

### Billing and governance

- [x] AWS Budgets alerts in the dev account (1.0d1).
- [ ] AWS Budgets for prod, and Cost Anomaly Detection alerts per account (see cost notes below).
- [ ] Activate the `Project` / `Environment` **cost allocation tags** in the Billing console (tags
      are applied by Terraform but not reportable until activated).
- [ ] Org-level CloudTrail, GuardDuty (incl. EKS protection), AWS Config, and S3 account-level
      Block Public Access.
- [ ] Prod: consider a Business support plan.

### External accounts / secrets

- [ ] OpenAI API key (kagent) and any other third-party credentials, to be stored in
      Secrets Manager (`karchistrate-<env>/kagent`).
- [ ] On-call destination (PagerDuty / Slack workspace for AWS Chatbot / email list) for the alert SNS topic.

## 2. Terraform inputs to fix before first `apply`

- [x] **`kubernetes_version`** in both env roots → `1.34` (the Apache Spark K8s Operator
      chart requires >= 1.34; 1.31 was past standard support — extended-support rate
      ~6× control-plane price). Clusters are not applied yet, so no stepped upgrade is
      needed; on a LIVE cluster EKS upgrades one minor at a time (1.31 → 1.32 → 1.33 → 1.34).
- [ ] Prod `public_access_cidrs = ["0.0.0.0/0"]` → admin/VPN CIDRs (or private-only endpoint).
- [x] AWS Load Balancer Controller IAM policy → the official one of v3.8.0 (1.0d2). `scripts/aws/deploy-prereqs.sh` installs the chart of that release (1.0d3).
- [x] ExternalDNS policy → only the zone of the domain (1.0d2).
- [x] Graviton node groups (D48), and `opensearch` and `spark` only with their product (1.0d2).
- [ ] `grafana_role_group_ids` in each env root → Identity Center group IDs (ADMIN/EDITOR/VIEWER).
- [x] Region: from the settings file, for the env roots, the state bucket and the zones (1.0d2). dev is `us-east-2`.
- [ ] CIDRs confirmed for prod.

## 3. After `terraform apply`

- [x] `scripts/aws/up.sh` writes the kubeconfig, and `scripts/aws/node-test.sh` tests the cluster.
- [x] The core (`products: [kagent]`) on the cluster: `scripts/aws/platform-test.sh` passed on 2026-12-30 (1.0d4).
- [ ] The other tiers on EKS: none of them has run there (Phase D, D.5).
- [x] `scripts/aws/down.sh` with Argo CD and the core in the cluster: nothing left in any region that costs money (1.0d5).
- [ ] The real cost of 1.0d: on the bill from 2027-01-02 on. It goes into the private configuration repo.
- [ ] Add-ons healthy: `aws eks list-addons --cluster-name karchistrate-<env>`; `kubectl top nodes` works.
- [ ] Monitoring: Grafana login at `https://grafana.<domain>` (Keycloak), Prometheus targets up, a test
      alert reaches the SNS topic (Alertmanager Pod Identity). (With AMP on: `aws amp describe-scraper`.)
- [ ] Verify scrape targets in Grafana: `count by (job) (up)` — confirm `kube-state-metrics` (port 8080)
      and `node-exporter` (port 9100) jobs are `1`; fix ports in
      `modules/observability/templates/scrape-config.yaml.tftpl` if not.
- [ ] Grafana: add AMP workspace as a data source (AWS Data Sources → Amazon Managed Service for
      Prometheus); import Kubernetes dashboards (e.g. kube-prometheus mixin / Grafana.com 15757-15762).
- [ ] Subscribe on-call (PagerDuty / Slack via AWS Chatbot / email) to the `alerts_sns_topic_arn` output.
- [ ] Check AMP ingestion after 24h (CloudWatch `AWS/Usage` → `IngestionRate`) and trim series (see cost notes).

## 4. In-cluster prerequisites not yet delivered (IAM roles exist, workloads do not)

- [ ] Mirror images into ECR (`scripts/staging/mirror-images.sh` needs an ECR target).
- [x] kgateway + Gateway API CRDs: `scripts/aws/deploy-prereqs.sh` (1.0d3), like the next two and the certificate.
- [x] AWS Load Balancer Controller (SA `kube-system/aws-load-balancer-controller`).
- [x] ExternalDNS (SA `external-dns/external-dns`).
- [ ] Cluster Autoscaler (SA `kube-system/cluster-autoscaler`) — or replace with Karpenter. Until then the `general` group has 4 nodes in dev: the
      core needs about 88 pods, and an `m7g.large` takes 29.
- [x] The gateway's certificate: Let's Encrypt with cert-manager (1.0d3; the owner chose it over ACM, whose certificates only work
      on the load balancer, so TLS would end there and not at kgateway as on kind).
- [ ] prod: `environments/prod/prereqs/` for `deploy-prereqs.sh`.
- [x] AWS Secrets Manager entries for `products: [kagent]`: `scripts/bootstrap/seed-aws-secrets.sh` (1.0d3).
- [ ] The other products' entries: add their keys to `kind_of()` in that script. `karchistrate-<env>/{kafka,argo-workflows,opensearch,…}`
      (`opensearch`: `admin-password`, `kibanaserver-password`, `dashboards-oidc-client-secret`,
      `dashboards-cookie-password`, `llm-gateway-api-key`, `data-prepper-oidc-client-secret` — see
      environments/<env>/opensearch/manifests/external-secrets.yaml).
- [x] OpenSearch (phase 3) Terraform: `modules/eks` `node_groups[*].taints` + `ami_type` (pinned
      `AL2023_x86_64_STANDARD`, whose `/etc/sysctl.conf` already sets `vm.max_map_count=524288` — no
      launch-template user data needed); dedicated `opensearch` node group in both env roots
      (label `workload=opensearch`, taint `dedicated=opensearch:NO_SCHEDULE`); S3 bucket
      `<prefix>-opensearch-snapshots` (SSE-S3, BucketOwnerEnforced, TLS-only policy, public access
      blocked, abort-incomplete-MPU lifecycle) + `pod-identity-role` for SA `opensearch/opensearch`;
      ECR repos `opensearch`, `opensearch-dashboards`, `opensearch-operator`, `opensearch-mcp-server`,
      `busybox`, `python`, `data-prepper`, `cert-manager-{controller,webhook,cainjector,startupapicheck,acmesolver}`,
      `trust-manager`; outputs `cluster_oidc_issuer_url`, `opensearch_snapshots_bucket`.
- [ ] OpenSearch on the first EKS run: confirm `repository-s3` picks up the Pod Identity credentials
      (`POST _snapshot/platform-s3/_verify`; fallback IRSA — see platforms/opensearch/README.md §7),
      paste `terraform output cluster_oidc_issuer_url` into
      `environments/<env>/opensearch/manifests/security/securityconfig.yaml`, push the platform-BUILT
      `opensearch` / `opensearch-mcp-server` images (not the upstream tags) to ECR.
- [ ] Cluster Autoscaler + the multi-AZ `opensearch` node group: scaling a single ASG across AZs can
      pick the wrong AZ for an AZ-bound EBS volume. Keep `min_size` = 3 (one node per AZ) or split the
      group per AZ (`balance-similar-node-groups`) before enabling scale-up for it.
- [x] Argo CD OIDC client secret: from AWS Secrets Manager through External Secrets (1.0d3).

## 5. GitOps placeholders (`infrastructure/environments/{dev,prod}`)

- [ ] ECR account id `111122223333` → real account id (22 files in dev, same in prod).
- [x] EKS OIDC issuer id → the setting `aws.oidcIssuer`, which `scripts/aws/up.sh` writes (1.0d2).
- [ ] OpenSearch node metrics: not scraped yet. The in-cluster Prometheus now exists (monitoring
      tier); what remains is a ServiceMonitor with a client cert (platforms/opensearch §7).
- [ ] `*.dev.example.com` / `*.example.com` hostnames → real domain.
- [ ] Seed AWS SM `karchistrate-<env>/monitoring` (`grafana-oidc-client-secret`, `grafana-admin-password`)
      and route `grafana.<domain>` (gateway cert + Route53).
- [ ] Argo Workflows / Argo Events `ServiceMonitor`s are **off** in dev/prod (and kind). Turning one
      on (`controller.metrics.serviceMonitor.enabled` in `argo-events-values.yaml`,
      `controller.serviceMonitor.enabled` in `argo-workflows-values.yaml`) **requires Prometheus**:
      the Prometheus Operator CRDs (`monitoring.coreos.com`) must exist or the Argo CD sync fails
      ("failed to discover server resources for group version monitoring.coreos.com/v1"). The
      monitoring tier now installs them in every env, so these can be flipped on (add
      `release: kube-prometheus-stack` to their labels).

## 6. Terraform still to build

Already present: VPC (`modules/vpc`), EKS (incl. node-group taints), ECR (`modules/ecr`), Pod
Identity roles, S3 buckets for Argo Workflows artifacts and OpenSearch snapshots, AMP/AMG.

- [x] **Route53** zone: made by hand, and Terraform only reads it, so `destroy` keeps it (1.0d2).
- [ ] **S3** buckets: CloudNativePG backups (Barman → S3 + Pod Identity role), Velero cluster backups,
      access logs. Add versioning + lifecycle rules to the Argo Workflows artifact bucket.
- [ ] **ECS** — decide the use case (if this meant **ECR**, it already exists in `modules/ecr`).
- [ ] **VPC endpoints** (S3 gateway, ECR api/dkr, STS, Secrets Manager, APS) — cuts NAT data cost.
- [ ] **KMS** CMK for EKS secrets envelope encryption (`encryption_config` on the cluster).
- [ ] EKS control-plane logging (`enabled_cluster_log_types`) → CloudWatch.
- [ ] Optional: Karpenter (node provisioning), WAF on the public ALB/NLB.
- [ ] Optional: Grafana dashboards/data sources as code via the `grafana` Terraform provider.
- [ ] Optional: expose `scrape_interval` through `modules/platform` (e.g. `60s` in dev to halve AMP cost).

## Cost notes (approximate, us-east-1 — verify on the AWS pricing pages)

| Item | Pricing model | Rough monthly |
| --- | --- | --- |
| EKS control plane | $0.10/hr (standard support), ~$0.60/hr (extended support) | ~$73 (or ~$438 extended) |
| metrics-server, kube-state-metrics, node-exporter | free add-ons; use node CPU/memory only | ~$0 |
| AMP ingestion | ~$0.90 per 10M samples (first 2B), ~$0.35 per 10M after | **largest observability cost** |
| AMP storage / query | ~$0.03/GB-month; ~$0.10 per 1B samples queried | small |
| AMP managed scraper | ~$0.04/collector-hour + per-sample collection fee | ~$30+ |
| Amazon Managed Grafana | ~$9 per active editor/admin, ~$5 per active viewer, per month | users × rate |
| KMS key, SNS, CloudWatch logs | $1/key; pennies | ~$1–5 |

AMP ingestion estimate: active series × samples/min × 43,200 min. At 30s scrape, 100k series ≈ 8.6B
samples/month ≈ **~$400/month per env**. Biggest levers: drop unused high-cardinality metrics
(apiserver histogram buckets, cAdvisor per-container series) via `metric_relabel_configs`, and a 60s
interval in dev. If dev cost matters more than parity, an in-cluster Prometheus/Grafana via Argo CD
costs only node CPU/memory + EBS.

### Option 2: Drop Managed Prometheus entirely (saves ~$430+/mo per env)

- [x] Decide: keep AMP, or switch to self-managed — **self-managed in dev and prod** (Terraform
      `enable_managed_prometheus = false` in both env roots; set it back to `true` to restore AMP).

For a small cluster tracking 100k metrics, paying ~$400/month just for ingestion is highly
inefficient. AMP can be eliminated entirely
([cubeapm review](https://cubeapm.com/blog/amazon-managed-service-prometheus-pricing-review/)).

- **Architecture:** a fully self-managed, open-source **Prometheus Operator** stack
  (`kube-prometheus-stack`) inside EKS. Store metrics on Amazon EBS volumes, or add open-source
  long-term storage — **VictoriaMetrics** or **Thanos** — backed by a cheap S3 bucket
  ([VictoriaMetrics](https://victoriametrics.com/blog/managed-prometheus-pricing/),
  [cubeapm](https://cubeapm.com/blog/amazon-managed-service-prometheus-pricing-review/)).
- **Cost impact:** ingestion fee drops from **$400+ to $0**. Trade-off: a few dollars of EBS/S3, node
  CPU/memory for Prometheus (plan several GiB RAM per ~100k active series), and operating it yourself
  (upgrades, HA, retention, backups).
- **Implementation in this repo:**
  - [x] Deliver `kube-prometheus-stack` (+ Grafana, Alertmanager) as a GitOps product via Argo CD —
        the `monitoring` tier ([platforms/monitoring](../../platforms/monitoring/README.md)).
  - [x] metrics-server stays an EKS add-on; the kube-state-metrics / node-exporter add-ons are only
        installed with AMP (`eks-addons` `install_prometheus_exporters`) — the chart ships its own.
  - [x] Gate `module "observability"`: `enable_managed_prometheus` / `enable_managed_grafana`
        (the SNS alert topic + KMS key always stay; Alertmanager publishes via Pod Identity).
  - [ ] If Thanos/VictoriaMetrics: Terraform an S3 bucket + Pod Identity role for the sidecar/store.
  - [x] Grafana SSO via the existing Keycloak (OIDC client `grafana` owned by the product).
  - [ ] Bonus: `ServiceMonitor`/`PodMonitor` CRs (Strimzi, CNPG, Argo) work again — flip the
        Argo Workflows/Events `serviceMonitor.enabled` values on (see section 5). Spark and Polaris
        monitors already ship in every env.

#### Grafana: Amazon Managed Grafana vs self-managed

**Which is standard:** AMG is the usual choice for AWS-native teams that use IAM Identity Center.
With Keycloak as your identity provider and Prometheus in the cluster, the usual pattern is
self-managed Grafana deployed through GitOps. That gives the same SSO, role mapping and
dashboards-as-code in kind, dev and prod. The cost is that you run it yourself: upgrades, plus
database backups through CloudNativePG to S3.

Why that applies here:

- **Auth fit:** AMG supports only `AWS_SSO` (IAM Identity Center) and `SAML`
  (`grafana_authentication_providers` in `modules/observability`), not OIDC. Keycloak would be a
  separate SAML integration that exists only in dev/prod, while every other platform UI uses
  Keycloak OIDC.
- **Cost:** AMG bills per active user, per workspace, per month (see the cost table above), with a
  one-editor minimum per workspace. Self-managed Grafana OSS has no licence fee; it costs node
  CPU/memory plus a small CloudNativePG database.
- **Reachability:** with Prometheus in the cluster, AMG would also need a VPC connection to query it.

- [x] Decision: self-managed Grafana (Keycloak OIDC, own CloudNativePG database) in every env; the
      AMG workspace is gated off (`enable_managed_grafana = false` in both env roots).
- [ ] CloudNativePG backups (Barman Cloud → S3 + Pod Identity) for `grafana-db`, together with the
      other CNPG clusters (section 6).
