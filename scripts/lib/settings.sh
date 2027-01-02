#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# The settings of this installation (docs/adr/0013), for scripts. Source it, or run it:
# scripts/lib/settings.sh fill <file>
#
#   settings        all of them, as one YAML document on stdout
#   setting <key>   one of them: domain, namePrefix, registry, repoURL, revision,
#                   models.default, models.<provider>, aws.accountId, aws.region, or the
#                   derived registryHost and registryPath. An error if it is not set.
#   settings_files  the files that they come from, one per line. A later one wins.
#   eks_cluster     for dev and prod: KUBECONFIG, if it isn't set, becomes the file that scripts/aws/up.sh
#                   wrote. An error if it is of a kind cluster: ~/.kube/config often is.
#   same_domain_as_cluster  for kind: an error if the platform that KUBECONFIG leads to runs under another
#                   domain. For scripts that would write ours into it.
#   fill <file>     the file with every ${settings.<key>} filled in, on stdout. For
#                   what Argo CD doesn't deploy; the chart infrastructure/environments
#                   does the same for the rest.
#
# <env> is SETTINGS_ENVIRONMENT (default: kind), and its file is infrastructure/environments/<env>/settings.yaml.
#   kind        that file has defaults that work for anybody. SETTINGS_FILE is laid over it, so it needs only the
#               keys that differ. A list in it replaces the default list.
#   dev, prod   that file is a template with made-up values. SETTINGS_FILE replaces it, so a setting that is
#               missing there is an error, and never comes from the template.
# Below both is infrastructure/environments/values.yaml, with the defaults that are the same everywhere: the AI models. They are
# no property of an installation like its account, so dev and prod get them too.
# In both, a SETTINGS_FILE that doesn't exist and a key that nobody knows are errors. This is the only place that
# decides so: every script, and scripts/staging/render-apps.sh, takes the settings from here.
#
# SETTINGS_MERGED: a file that has them all already, taken as it is (render-apps.sh, deploy-argo-cd.sh).
# Needs yq. Bash 3.2-safe (macOS).
# ---------------------------------------------------------------------------
_SETTINGS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

settings_files() {
  local env="${SETTINGS_ENVIRONMENT:-kind}" default
  default="$_SETTINGS_ROOT/infrastructure/environments/$env/settings.yaml"
  if [[ -z "${SETTINGS_FILE:-}" ]]; then printf '%s\n' "$default"; return; fi
  if [[ ! -f "$SETTINGS_FILE" ]]; then
    echo "Error: there is no file $SETTINGS_FILE (SETTINGS_FILE). Nothing falls back to the settings of this repo." >&2
    return 1
  fi
  [[ "$env" != kind ]] || printf '%s\n' "$default"
  printf '%s\n' "$SETTINGS_FILE"
}

# _settings_known <file>: an error that names each key of the file that doesn't exist, on every level. With defaults below it, a
# misspelled key would otherwise do nothing. Helm checks the values too, with the same schema (infrastructure/bootstrap/values.schema.json).
_settings_known() {
  local chart="$_SETTINGS_ROOT/infrastructure/bootstrap" known keys unknown
  [[ -f "$chart/values.schema.json" ]] || return 0 # render-apps.sh of a commit from before the settings
  # Of the settings every level: whatever is in a `properties` of the schema. A path there has `properties` between its keys, and
  # `items` for the place in a list.
  known="$(yq -r '.definitions.settings | .. | select(parent | key == "properties") | path | .[2:] | map(select(. != "properties"))
      | "global.settings." + join(".")' "$chart/values.schema.json"
    yq -r '.properties.applicationSets.properties | keys | .[] | "applicationSets." + .' "$chart/values.schema.json"
    yq -r '((keys | .[]), (.global | keys | .[] | "global." + .), "global.settings")' "$chart/values.yaml")" || return 1
  # Written to stand each part being absent, and a file without any content.
  keys="$(yq -r '(. // {}) | ((keys | .[]), ((.global // {}) | keys | .[] | "global." + .),
      ((.applicationSets // {}) | keys | .[] | "applicationSets." + .))' "$1" 2>/dev/null \
    && yq -r '(.global.settings // {}) | .. | path | select(length > 2 and (.[-1] | tag) != "!!int")
      | (.[] | select(tag == "!!int")) = "items" | join(".")' "$1" 2>/dev/null)" \
    || { echo "Error: $1 isn't a YAML file with settings." >&2; return 1; }
  unknown="$(grep -vxF -e "$known" <<<"$keys" | grep . || true)"
  [[ -n "$unknown" ]] || return 0
  echo "Error: $1 has a key that doesn't exist: $(paste -sd' ' - <<<"$unknown")" >&2
  echo "  A setting looks like this: {global: {settings: {domain: lab.example.test}}}. All of them: infrastructure/bootstrap/values.schema.json" >&2
  return 1
}

settings() {
  local files file defaults="$_SETTINGS_ROOT/infrastructure/environments/values.yaml"
  local -a list=()
  if [[ -n "${SETTINGS_MERGED:-}" ]]; then cat "$SETTINGS_MERGED"; return; fi
  files="$(settings_files)" || return 1
  while IFS= read -r file; do _settings_known "$file" || return 1; list+=("$file"); done <<<"$files"
  [[ -f "$defaults" ]] || defaults=/dev/null # render-apps.sh of a commit from before them
  yq ea '. as $i ireduce ({}; . * ($i // {}))' <(yq '{"global": (. // {})}' "$defaults") "${list[@]}"
}

setting() {
  local all value
  case "$1" in # derived, as in the chart
    registryHost) value="$(setting registry)" || return 1; printf '%s\n' "${value%%/*}"; return ;;
    registryPath) value="$(setting registry)" || return 1; printf '%s\n' "${value#*/}"; return ;;
  esac
  all="$(settings)" || return 1
  value="$(yq -r ".global.settings.$1 // \"\"" <<<"$all")" || return 1
  [[ -n "$value" ]] || { echo "Error: no global.settings.$1 in $(settings_files | paste -sd' ' -)" >&2; return 1; }
  printf '%s\n' "$value"
}

same_domain_as_cluster() {
  local ours theirs
  ours="$(setting domain)" || return 1
  theirs="$(kubectl -n argocd get applications.argoproj.io kind-applicationsets --ignore-not-found --request-timeout=10s \
    -o jsonpath='{.spec.source.helm.valuesObject.settings.domain}' 2>/dev/null)" || return 0 # no platform there yet
  [[ -n "$theirs" && "$theirs" != "$ours" ]] || return 0
  echo "Error: the platform on this cluster runs under $theirs, and your settings say $ours." >&2
  echo "  Those come from: $(settings_files | paste -sd' ' -)" >&2
  echo "  Is SETTINGS_FILE missing in this shell?" >&2
  return 1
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
