#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Karchistrate platform on a local kind cluster, for anyone (QUICKSTART.md).
#
#   quickstart.sh up [<product or profile>...] [--without <product>[,<product>...]]
#                    [--yes] [--skip-host-setup]
#       Check prerequisites and Docker resources, create the kind cluster, bootstrap
#       Argo CD with the stranger-safe defaults (local CA, fresh databases, no owner
#       tokens), add the managed /etc/hosts block and trust the local CA (sudo),
#       wait for the apps, then print the URLs and the seeded login.
#       Every product by default. With names, only those and everything they need;
#       --without leaves products out, and every product that needs them.
#   quickstart.sh products              list the products, their memory and needs, and the profiles
#   quickstart.sh hosts [<ip>]          (re)write the /etc/hosts block [127.0.0.1]
#   quickstart.sh teardown [--purge]    delete the cluster and the /etc/hosts block;
#                                       --purge also deletes the persisted data and
#                                       this machine's local CA (and untrusts it)
#
# Env:
#   SETTINGS_FILE       your own values, only what differs from the defaults: domain, cluster name,
#                       repository (QUICKSTART.md). A file that is named but missing is an error
#   ARGOCD_REPO_TOKEN   read token, only for a private fork
#   GHCR_USER/GHCR_TOKEN  read credentials, only for private images
#   ANTHROPIC_API_KEY   optional: Claude, the default model of the agents
#   OPENAI_API_KEY      optional: OpenAI, for agents that choose it, OpenSearch's RAG and agentgateway's LLM route
#   ARGOCD_TARGET_REVISION  deploy a pushed branch instead of main
#   QUICKSTART_WAIT     seconds to wait for all apps to be Healthy [3600]
#   QUICKSTART_FORCE=1  skip the Docker memory check
# Options for a cluster that others use too (public certificate, other machines): README.md.
# ---------------------------------------------------------------------------
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=SCRIPTDIR/lib-hosts.sh
source "$SCRIPT_DIR/lib-hosts.sh"
# shellcheck source=SCRIPTDIR/../../scripts/lib/model-keys.sh
source "$REPO_ROOT/scripts/lib/model-keys.sh"

CLUSTER_NAME="$(setting namePrefix)"
KIND_KUBECONFIG="$HOME/.kube/config_kind"
# `hosts` follows an exported KUBECONFIG (e.g. a remote kind cluster); `up` always uses kind's.
export KUBECONFIG="${KUBECONFIG:-$KIND_KUBECONFIG}"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/karchistrate"
TLS_DIR="${TLS_DIR:-$STATE_DIR/tls}"
OVERLAY="$STATE_DIR/quickstart-values.yaml"
LOCAL_MOUNT="$REPO_ROOT/local_mount"
LOGIN_USER="platform-admin"

die() { echo "Error: $*" >&2; exit 1; }
usage() { sed -n '3,29p' "$0" | sed 's/^# \{0,1\}//'; exit "${1:-0}"; }

# --- Products ----------------------------------------------------------------
# One ApplicationSet each (infrastructure/environments/kind/appsets/), which also says what it needs.
# Memory: observed working set on the owner's cluster, MiB (2026-12-30, after a full run of all suites).
BASE_MIB=8300 # always there: Kubernetes, kgateway, Argo CD, and Keycloak with what it needs (the products with 0)
product_mib() {
    case "$1" in
        shared-infra | cert-manager | postgres | rustfs | keycloak) echo 0 ;;
        kafka) echo 3400 ;; opensearch) echo 3700 ;; monitoring) echo 2300 ;;
        substrate) echo 700 ;; spark) echo 600 ;; polaris) echo 500 ;;
        clickhouse) echo 1600 ;; argo-workflows | kagent) echo 400 ;; *) echo 100 ;;
    esac
}
product_desc() {
    case "$1" in
        agentgateway) echo "AI/MCP gateway (LLM egress, JWT policies) + its UI" ;;
        kafka) echo "Strimzi Kafka with Keycloak OAuth" ;;
        monitoring) echo "Prometheus, Alertmanager, Grafana" ;;
        argo-workflows) echo "Argo Workflows + Events" ;;
        polaris) echo "Apache Polaris (Iceberg REST catalog)" ;;
        substrate) echo "Agent Substrate (runs kagent agents)" ;;
        kagent) echo "kagent (agents, UI)" ;;
        spark) echo "Spark operator + History Server" ;;
        clickhouse) echo "ClickHouse (analytics SQL; alpha operator)" ;;
        opensearch) echo "OpenSearch + Dashboards (RAG, traces)" ;;
        jaeger) echo "Jaeger tracing UI" ;;
        agentregistry) echo "Agent Registry" ;;
    esac
}
product_url() {
    case "$1" in
        rustfs | agentgateway | kagent | spark | opensearch | jaeger | agentregistry) echo "https://$1.$KIND_DOMAIN" ;;
        keycloak) echo "https://iam.$KIND_DOMAIN/realms/platform/account" ;;
        monitoring) echo "https://grafana.$KIND_DOMAIN" ;;
        argo-workflows) echo "https://workflows.argo.$KIND_DOMAIN" ;;
    esac
}
in_list() { [[ " $2 " == *" $1 "* ]]; }

# products [<values file>]: what the root Application deploys with it, in the order of the waves, one line each:
# <product> <what it needs>...
products() {
    local file
    local -a values=()
    while IFS= read -r file; do [[ -z "$file" ]] || values+=("$file"); done < <(tr ':' '\n' <<<"${BOOTSTRAP_VALUES_EXTRA:-}")
    [[ $# == 0 ]] || values+=("$1")
    "$REPO_ROOT/scripts/staging/render-apps.sh" sets kind ${values[@]+"${values[@]}"} | yq -o json -I 0 'select(. != null) | .metadata' \
        | jq -rs 'sort_by((.annotations["argocd.argoproj.io/sync-wave"] | tonumber), .name)[]
            | "\(.name | ltrimstr("kind-")) \(.annotations["platform.karchistrate.dev/requires"] // "" | gsub("[, ]+"; " "))"'
}
selection() { printf 'applicationSets:\n  products: [%s]\n' "$1"; } # <products, comma-separated>

# choose <products and profiles> <products to leave out>, both separated by commas. Sets
#   ACTIVE     what gets deployed, as `products` prints it
#   SELECTION  the products for the bootstrap; empty: what its values say, which is all of them by default
choose() {
    local tmp name need needs without=" ${2//,/ } " kept="" why=""
    SELECTION=""
    if [[ -n "${1//,/}" ]]; then
        SELECTION="keycloak,$1" # you sign in with it
        tmp="$(mktemp)"; selection "$SELECTION" >"$tmp"
        ACTIVE="$(products "$tmp")" || { rm -f "$tmp"; exit 1; }
        rm -f "$tmp"
    else
        ACTIVE="$(products)" || exit 1
    fi
    [[ -n "${2//,/}" ]] || return 0
    for name in ${2//,/ }; do
        grep -q "^$name " <<<"$ACTIVE" || die "there is no product '$name' to leave out (see: $0 products)."
    done
    # A product comes after all that it needs, so one pass finds everything that needs what is left out.
    while read -r name needs; do
        for need in $needs; do
            if ! in_list "$name" "$without" && in_list "$need" "$without"; then
                without="$without$name "
                why="$why"$'\n'"  also without $name (needs $need)"
            fi
        done
        in_list "$name" "$without" || kept="$kept"$'\n'"$name $needs"
    done <<<"$ACTIVE"
    ! in_list keycloak "$without" || die "Keycloak and what it needs is always there: you sign in with it.$why"
    [[ -z "$why" ]] || echo "Left out:$why"
    ACTIVE="${kept#$'\n'}"
    SELECTION="$(awk '{ print $1 }' <<<"$ACTIVE" | paste -sd, -)"
}
active() { awk '{ print $1 }' <<<"$ACTIVE"; }
active_mib() {
    local name sum=$BASE_MIB
    for name in $(active); do sum=$((sum + $(product_mib "$name"))); done
    echo "$sum"
}

list_products() {
    local name needs need shown profile
    choose "" ""
    printf '%-15s %7s  %-50s %s\n' PRODUCT "~MEMORY" "NEEDS" "WHAT"
    printf '%-15s %7s  %-50s %s\n' "(always)" "$(gib "$BASE_MIB")" "-" "Kubernetes, kgateway, Argo CD, and Keycloak with what it needs"
    while read -r name needs; do
        [[ "$(product_mib "$name")" != 0 ]] || continue
        shown=""
        for need in $needs; do [[ "$(product_mib "$need")" == 0 ]] || shown="$shown${shown:+ }$need"; done
        printf '%-15s %7s  %-50s %s\n' "$name" "$(gib "$(product_mib "$name")")" "${shown:--}" "$(product_desc "$name")"
    done <<<"$ACTIVE"
    echo
    while read -r profile needs; do
        choose "$profile" ""
        echo "Profile $profile: $needs, and what they need: $(gib "$(active_mib)")"
    done < <(yq -r 'to_entries[] | .key + " " + (.value | join(" "))' "$REPO_ROOT/infrastructure/environments/profiles.yaml")
    echo
    echo "Only some:       $0 up <product or profile>...   (with everything they need, e.g. up kagent)"
    echo "All but some:    $0 up --without <product>[,<product>...]   (and all that needs them)"
}
gib() { awk -v m="$1" 'BEGIN { printf "%.1f GiB", m / 1024 }'; }

# --- Checks ------------------------------------------------------------------
check_tools() { # <command>...
    local cmd missing=""
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
    done
    [[ -z "$missing" ]] || die "missing tools:$missing (see QUICKSTART.md)."
    grep -q mikefarah <<<"$(yq --version 2>&1)" || die "yq must be mikefarah/yq v4 (https://github.com/mikefarah/yq), not the Python yq."
}

check_prereqs() {
    check_tools docker kind kubectl helm yq jq openssl curl git
    docker info >/dev/null 2>&1 || die "Docker is not running (or this user can't reach it)."
}

check_resources() {
    local need_mib="$1" mem_bytes ncpu have_mib min_mib rec_mib
    read -r mem_bytes ncpu < <(docker info --format '{{.MemTotal}} {{.NCPU}}')
    have_mib=$((mem_bytes / 1048576))
    # Every kind node sees the whole Docker VM, so usage (plus page cache for
    # Kafka/OpenSearch and startup peaks) is the limit, not the pods' requests.
    min_mib=$((need_mib * 13 / 10))
    rec_mib=$((need_mib * 9 / 5))
    echo "Docker: $(((have_mib + 512) / 1024)) GiB memory, $ncpu CPUs. Selected products: ~$(((need_mib + 1023) / 1024)) GiB in use;" \
         "minimum $(((min_mib + 1023) / 1024)) GiB, recommended $(((rec_mib + 1023) / 1024)) GiB."
    # Docker Desktop reports about 1 GiB less than its setting (e.g. 40 GB -> 39.1 GiB).
    have_mib=$((have_mib + 1024))
    if ((have_mib < min_mib)); then
        if [[ "${QUICKSTART_FORCE:-0}" == "1" ]]; then
            echo "WARNING: below the minimum (QUICKSTART_FORCE=1); expect evictions and restarts."
        else
            echo "Error: give Docker more memory (Docker Desktop: Settings > Resources), or install fewer products:" >&2
            echo "       $0 products   (QUICKSTART_FORCE=1 skips this check)" >&2
            exit 1
        fi
    elif ((have_mib < rec_mib)); then
        echo "WARNING: below the recommended memory; the first sync may be slow."
    fi
    ((ncpu >= 8)) || echo "WARNING: fewer than 8 CPUs (12+ recommended for every product); the bootstrap will be slow."
}

check_tokens() {
    if [[ -z "${ARGOCD_REPO_TOKEN:-}" && "${ARGOCD_REPO_PUBLIC:-0}" != "1" ]]; then
        local url
        url="$(setting repoURL)" || exit 1
        if GIT_TERMINAL_PROMPT=0 git ls-remote "$url" HEAD >/dev/null 2>&1 </dev/null; then
            export ARGOCD_REPO_PUBLIC=1
            echo "GitOps repo is public: Argo CD reads it without a token."
        else
            die "$url is not publicly readable: export ARGOCD_REPO_TOKEN (fine-grained, Contents: read)."
        fi
    fi
    [[ -n "${GHCR_TOKEN:-}${GITHUB_TOKEN:-}" ]] || echo "No GHCR_TOKEN: images are pulled anonymously. They are public."
    local key missing=()
    for key in ANTHROPIC_API_KEY OPENAI_API_KEY; do [[ -n "${!key:-}" ]] || missing+=("$key"); done
    if [[ ${#missing[@]} -gt 0 ]]; then
        without_model_keys "${missing[@]}" || exit 1
        echo "  To add a key later: export it and run scripts/bootstrap/deploy-kagent.sh."
    fi
    [[ "${KIND_PUBLIC_TLS:-0}" != 1 ]] || echo "KIND_PUBLIC_TLS=1: the gateway gets a Let's Encrypt certificate, and *.$KIND_DOMAIN a DNS record in Cloudflare."
}

# --- Steps -------------------------------------------------------------------
write_overlay() {
    mkdir -p "$STATE_DIR"
    if [[ -n "$SELECTION" ]]; then
        { echo "# Written by kind/scripts/quickstart.sh up."; selection "$SELECTION"; } >"$OVERLAY"
        export BOOTSTRAP_VALUES_EXTRA="${BOOTSTRAP_VALUES_EXTRA:+$BOOTSTRAP_VALUES_EXTRA:}$OVERLAY"
    else
        rm -f "$OVERLAY"
    fi
}

host_setup() {
    local names=() name
    while IFS= read -r name; do names+=("$name"); done < <(kind_gateway_hostnames)
    echo "==> /etc/hosts block (${#names[@]} names -> 127.0.0.1) and trusting the local CA (sudo)..."
    sudo -v
    hosts_write 127.0.0.1 quickstart "${names[@]}"
    "$SCRIPT_DIR/use-cluster.sh" trust-ca local
    echo "==> Checking that every name resolves to 127.0.0.1..."
    hosts_check 127.0.0.1 "${names[@]}" || die "some names don't resolve to 127.0.0.1 (a VPN or DNS override?). See QUICKSTART.md."
}

wait_for_apps() {
    local timeout="${QUICKSTART_WAIT:-3600}" deadline counts total healthy last="" changed=$SECONDS nudged="" app
    deadline=$((SECONDS + timeout))
    echo "==> Waiting for every Argo CD Application to be Synced and Healthy (up to ${timeout}s)..."
    while :; do
        counts="$(kubectl -n argocd get applications.argoproj.io -o json 2>/dev/null \
            | jq -r '"\(.items | length) \([.items[] | select(.status.health.status == "Healthy" and .status.sync.status == "Synced")] | length)"' \
            || echo "0 0")"
        read -r total healthy <<<"$counts"
        if [[ "$counts" != "$last" ]]; then echo "    $healthy/$total Synced+Healthy"; last="$counts"; changed=$SECONDS; fi
        ((total > 0 && healthy == total)) && return 0
        # A RollingSync step can finish without syncing an app: it stays OutOfSync/Missing
        # with auto-sync left disabled and no operation. Sync it once (as in the Argo CD
        # UI), with its own sync options. Once per stall.
        if ((SECONDS - changed >= 300)) && [[ "$nudged" != "$counts" ]]; then
            nudged="$counts"
            while read -r app opts; do
                [[ -n "$app" ]] || continue
                echo "    $app was skipped by its RollingSync step; syncing it once."
                kubectl -n argocd patch applications.argoproj.io "$app" --type merge \
                    -p "{\"operation\":{\"initiatedBy\":{\"username\":\"quickstart\"},\"sync\":{\"syncOptions\":$opts}}}" >/dev/null
            done < <(kubectl -n argocd get applications.argoproj.io -o json | jq -r '.items[]
                | select(.status.sync.status == "OutOfSync" and .status.operationState == null
                         and .spec.syncPolicy.automated.enabled == false)
                | "\(.metadata.name) \(.spec.syncPolicy.syncOptions // [] | tojson)"')
        fi
        if ((SECONDS >= deadline)); then
            echo "WARNING: not all apps are Healthy yet; check: kubectl -n argocd get applications" >&2
            return 0
        fi
        sleep 30
    done
}

print_summary() {
    local name password
    password="$(kubectl -n keycloak get secret keycloak-local-vault -o jsonpath='{.data.platform-admin-password}' | base64 -d)"
    echo
    echo "=== Karchistrate is up ==="
    echo "Sign in with Keycloak as $LOGIN_USER / $password (generated for this cluster; see infrastructure/IDENTITIES.md)."
    echo "  https://cd.argo.$KIND_DOMAIN"
    for name in $(active); do product_url "$name" | sed 's/^/  /'; done
    echo "Argo CD break-glass admin password:"
    echo "  kubectl --kubeconfig $KUBECONFIG -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d"
    echo "kubectl: export KUBECONFIG=$KUBECONFIG"
    echo "Firefox keeps its own trust store: import $TLS_DIR/ca.crt there (QUICKSTART.md)."
}

cmd_up() {
    local wanted="" without="" yes="" skip_hosts="" answer
    while (($#)); do
        case "$1" in
            --without) [[ $# -ge 2 ]] || usage 1; without="$without,$2"; shift 2 ;;
            --without=*) without="$without,${1#--without=}"; shift ;;
            --yes | -y) yes=1; shift ;;
            --skip-host-setup) skip_hosts=1; shift ;;
            -h | --help) usage 0 ;;
            -*) usage 1 ;;
            *) wanted="$wanted,$1"; shift ;;
        esac
    done

    check_prereqs
    choose "${wanted#,}" "${without#,}"
    echo "Domain: $KIND_DOMAIN, with the settings of: $(settings_files | paste -sd' ' -)"
    echo "Products: $(active | paste -sd' ' -)"
    check_resources "$(active_mib)"
    check_tokens

    if grep -qx "$CLUSTER_NAME" < <(kind get clusters 2>/dev/null) && [[ -z "$yes" ]]; then
        read -r -p "kind cluster '$CLUSTER_NAME' exists and will be DELETED. Continue? [y/N] " answer
        [[ "$answer" == [yY]* ]] || die "aborted."
    fi

    write_overlay
    export TLS_DIR KUBECONFIG="$KIND_KUBECONFIG"
    "$SCRIPT_DIR/deploy-kind-argocd.sh"

    [[ -n "$skip_hosts" ]] || host_setup
    wait_for_apps
    bash "$REPO_ROOT/scripts/bootstrap/sync-keycloak-realm.sh" kind \
        || echo "WARNING: realm sync failed; re-run scripts/bootstrap/sync-keycloak-realm.sh kind"
    print_summary
    [[ -z "$skip_hosts" ]] || echo "Host setup skipped: run '$0 hosts' and 'kind/scripts/use-cluster.sh trust-ca' on the browser's machine."
}

cmd_hosts() {
    local ip="${1:-127.0.0.1}" names=() name
    while IFS= read -r name; do names+=("$name"); done < <(kind_gateway_hostnames)
    hosts_write "$ip" quickstart "${names[@]}"
    hosts_check "$ip" "${names[@]}" && echo "All ${#names[@]} names resolve to $ip."
}

untrust_ca() {
    local name="karchistrate-kind-local-ca"
    if [[ "$OSTYPE" == "darwin"* ]]; then
        sudo security remove-trusted-cert -d "$TLS_DIR/ca.crt" 2>/dev/null || true
        sudo security delete-certificate -c "$(openssl x509 -noout -subject -nameopt multiline -in "$TLS_DIR/ca.crt" \
            | awk -F' = ' '/commonName/ { print $2 }')" /Library/Keychains/System.keychain 2>/dev/null || true
    elif [[ -f "/usr/local/share/ca-certificates/$name.crt" ]]; then
        sudo rm -f "/usr/local/share/ca-certificates/$name.crt"
        sudo update-ca-certificates --fresh >/dev/null
    else
        local anchor
        for anchor in /etc/pki/ca-trust/source/anchors /etc/ca-certificates/trust-source/anchors; do
            if [[ -f "$anchor/$name.crt" ]]; then sudo rm -f "$anchor/$name.crt"; sudo update-ca-trust; fi
        done
    fi
    if command -v certutil >/dev/null 2>&1 && [[ -d "$HOME/.pki/nssdb" ]]; then
        certutil -d "sql:$HOME/.pki/nssdb" -D -n "$name" 2>/dev/null || true
    fi
    # WSL: trust-ca also added it to the Windows user Root store.
    if [[ -x /mnt/c/Windows/System32/certutil.exe ]] && grep -qi microsoft /proc/version 2>/dev/null; then
        /mnt/c/Windows/System32/certutil.exe -user -delstore Root \
            "$(openssl x509 -noout -serial -in "$TLS_DIR/ca.crt" | cut -d= -f2)" >/dev/null 2>&1 || true
    fi
}

cmd_teardown() {
    local purge=""
    [[ "${1:-}" == "--purge" ]] && purge=1
    command -v kind >/dev/null 2>&1 && kind delete cluster --name "$CLUSTER_NAME"
    echo "==> Removing the /etc/hosts block..."
    hosts_write "" removed || echo "WARNING: couldn't update $HOSTS_FILE; delete its '# BEGIN karchistrate' block by hand." >&2
    rm -f "$OVERLAY"
    if [[ -n "$purge" ]]; then
        echo "==> Deleting persisted data ($LOCAL_MOUNT) and this machine's local CA ($TLS_DIR)..."
        # The pods wrote as other UIDs: delete as root inside a throwaway container.
        [[ -d "$LOCAL_MOUNT" ]] && docker run --rm -v "$LOCAL_MOUNT:/data" busybox sh -c 'rm -rf /data/* /data/.[!.]*'
        if [[ -f "$TLS_DIR/ca.crt" ]]; then untrust_ca; fi
        rm -rf "$TLS_DIR"
    fi
    echo "Done."
}

# No default command: `up` deletes and rebuilds the cluster, so it must be asked for.
case "${1:-}" in
    up) shift; cmd_up "$@" ;;
    "" | -h | --help | help) usage 0 ;;
    -*) echo "Error: '$1' needs a command; did you mean: $0 up $*" >&2; exit 1 ;;
    products) check_tools helm yq jq; list_products ;;
    hosts) shift; cmd_hosts "$@" ;;
    teardown) shift; cmd_teardown "$@" ;;
    *) usage 1 ;;
esac
