#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# The settings of this installation (docs/adr/0013), for scripts. Source it, or run it:
# scripts/lib/settings.sh fill <file>
#
#   setting <key>   one of them: domain, namePrefix, registry, repoURL, revision,
#                   aws.accountId, aws.region, or the derived registryHost and
#                   registryPath. An error if it is not set.
#   eks_cluster     for dev and prod: KUBECONFIG, if it isn't set, becomes the file that scripts/aws/up.sh
#                   wrote. An error if it is of a kind cluster: ~/.kube/config often is.
#   fill <file>     the file with every ${settings.<key>} filled in, on stdout. For
#                   what Argo CD doesn't deploy; the chart infrastructure/environments
#                   does the same for the rest.
#
# They come from SETTINGS_FILE, or from infrastructure/environments/<env>/settings.yaml,
# where <env> is SETTINGS_ENVIRONMENT (default: kind). Needs yq. Bash 3.2-safe (macOS).
# ---------------------------------------------------------------------------
_SETTINGS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

setting() {
  local file value
  case "$1" in # derived, as in the chart
    registryHost) value="$(setting registry)" || return 1; printf '%s\n' "${value%%/*}"; return ;;
    registryPath) value="$(setting registry)" || return 1; printf '%s\n' "${value#*/}"; return ;;
  esac
  file="${SETTINGS_FILE:-$_SETTINGS_ROOT/infrastructure/environments/${SETTINGS_ENVIRONMENT:-kind}/settings.yaml}"
  value="$(yq -r ".global.settings.$1 // \"\"" "$file")" || return 1
  [[ -n "$value" ]] || { echo "Error: no global.settings.$1 in $file" >&2; return 1; }
  printf '%s\n' "$value"
}

eks_cluster() {
  local name context
  if [[ -z "${KUBECONFIG:-}" ]]; then
    name="$(setting namePrefix)" || return 1
    export KUBECONFIG="$HOME/.kube/config-eks-$name"
  fi
  context="$(kubectl config current-context 2>/dev/null)" \
    || { echo "Error: no cluster in KUBECONFIG=$KUBECONFIG. scripts/aws/up.sh writes the file." >&2; return 1; }
  [[ "$context" != kind-* ]] \
    || { echo "Error: KUBECONFIG=$KUBECONFIG is of the kind cluster $context, not of dev or prod." >&2; return 1; }
}

fill() {
  local text key value
  text="$(cat "$1")" || return 1
  for key in $(grep -oE '\$\{settings\.[A-Za-z.]+\}' "$1" | sort -u | sed -e 's/^${settings\.//' -e 's/}$//'); do
    value="$(setting "$key")" || return 1
    value="$(printf '%s' "$value" | sed 's/[&|\\]/\\&/g')"
    text="$(printf '%s\n' "$text" | sed "s|\\\${settings\\.$key}|$value|g")"
  done
  printf '%s\n' "$text"
}

[[ "${BASH_SOURCE[0]}" != "$0" ]] || "$@"
