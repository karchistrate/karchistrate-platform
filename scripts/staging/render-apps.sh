#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Render an environment as Argo CD does: the ApplicationSets, the Applications that
# they generate, and the manifests of every Application. Needs no cluster.
#
# Usage:
#   scripts/staging/render-apps.sh <env> <out dir> [<values file>...]
#       <out dir>/applicationsets.yaml       the ApplicationSets
#       <out dir>/apps/<application>.json    the Application
#       <out dir>/manifests/<application>.json   its objects, one per line, sorted
#       The settings are those of this installation, with SETTINGS_FILE if it is set (scripts/lib/settings.sh).
#       The values files are layered on them, as BOOTSTRAP_VALUES_EXTRA of
#       scripts/bootstrap/deploy-argo-cd.sh does.
#   scripts/staging/render-apps.sh sets <env> [<values file>...]
#       Print the ApplicationSets only.
#   scripts/staging/render-apps.sh root <env> [<values file>...]
#       Print the root Application only.
#   scripts/staging/render-apps.sh bootstrap <env> [<values file>...]
#       Print everything that the bootstrap chart installs: Argo CD, the AppProjects, the root Application.
#
# With the tenant documents of an installation as applicationSets.tenants in a values file, their Applications
# are rendered too (docs/adr/0014).
#   scripts/staging/render-apps.sh diff <out dir> <out dir>
#       Compare the manifests of two renders. Exit code 1 if they differ.
#
# To prove that a change deploys the same, render the commit before it too:
#   git worktree add /tmp/before origin/main
#   ROOT=/tmp/before scripts/staging/render-apps.sh kind /tmp/a
#   scripts/staging/render-apps.sh kind /tmp/b && scripts/staging/render-apps.sh diff /tmp/a /tmp/b
#
# Needs helm, kubectl (for kustomize), yq and jq.
# ---------------------------------------------------------------------------
set -euo pipefail
ROOT="${ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"
KUBE_VERSION="${KUBE_VERSION:-1.37.0}"
# Charts render their monitors only if the cluster has these.
API_VERSIONS=(monitoring.coreos.com/v1 monitoring.coreos.com/v1/{ServiceMonitor,PodMonitor,PrometheusRule})

die() { echo "Error: $*" >&2; exit 1; }
usage() { sed -n '/^# Usage:/,/^# ----/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }

if [[ "${1:-}" == diff ]]; then
  [[ $# == 3 && -d "$2/manifests" && -d "$3/manifests" ]] || usage
  if diff -r "$2/manifests" "$3/manifests" >/dev/null; then
    echo "identical: $(find "$2/manifests" -type f | wc -l) applications, $(cat "$2"/manifests/* | wc -l) objects"; exit 0
  fi
  diff -rq "$2/manifests" "$3/manifests" || true
  for file in "$2"/manifests/*; do
    other="$3/manifests/$(basename "$file")"
    [[ ! -f "$other" ]] || diff -u --label "before: $(basename "$file")" --label after <(jq -S . "$file") <(jq -S . "$other") || true
  done
  exit 1
fi

ONLY=""; case "${1:-}" in sets | root | bootstrap) ONLY="$1"; shift ;; esac
[[ $# -ge 1 && -d "$ROOT/infrastructure/environments/$1" ]] || usage
ENVIRONMENT="$1"; shift
if [[ -z "$ONLY" ]]; then [[ $# -ge 1 ]] || usage; OUT="$1"; shift; fi
CHART="$ROOT/infrastructure/environments"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
# shellcheck source=SCRIPTDIR/../lib/settings.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/settings.sh"
export SETTINGS_ENVIRONMENT="$ENVIRONMENT"
_SETTINGS_ROOT="$ROOT" # also of another commit
FILES=()
if [[ -f "$CHART/$ENVIRONMENT/settings.yaml" ]]; then settings >"$TMP/installation.yaml" || exit 1; FILES+=("$TMP/installation.yaml"); fi
FILES+=("$@")
VALUES=(-f "$TMP/values.yaml")
for file in ${FILES[@]+"${FILES[@]}"}; do [[ -f "$file" ]] || die "no file $file"; VALUES+=(-f "$file"); done
# Argo CD's own values, filled in as deploy-argo-cd.sh does.
[[ ${#FILES[@]} -eq 0 ]] || yq ea '. as $i ireduce ({}; . * $i)' "${FILES[@]}" >"$TMP/settings.yaml"
SETTINGS_MERGED="$TMP/settings.yaml" fill "$CHART/$ENVIRONMENT/bootstrap/values.yaml" >"$TMP/values.yaml"

# --- the ApplicationSets --------------------------------------------------
if [[ -f "$CHART/Chart.yaml" ]]; then
  # The root Application of the bootstrap chart has the values that Argo CD renders them with.
  # Without its subchart, which a new clone doesn't have in charts/ yet.
  cp -R "$ROOT/infrastructure/bootstrap" "$TMP/bootstrap"
  rm -rf "$TMP/bootstrap/charts" "$TMP/bootstrap/Chart.lock"
  if [[ "$ONLY" == bootstrap ]]; then
    mkdir "$TMP/bootstrap/charts" && cp -R "$ROOT/infrastructure/charts/argo-cd" "$TMP/bootstrap/charts/"
    helm template argocd "$TMP/bootstrap" -n argocd "${VALUES[@]}"; exit
  fi
  yq -i 'del(.dependencies)' "$TMP/bootstrap/Chart.yaml"
  helm template argocd "$TMP/bootstrap" -n argocd "${VALUES[@]}" \
    -s templates/applicationsets-app.yaml >"$TMP/root.yaml"
  [[ "$ONLY" != root ]] || { cat "$TMP/root.yaml"; exit 0; }
  yq '.spec.source.helm.valuesObject' "$TMP/root.yaml" >"$TMP/root-values.yaml"
  helm template applicationsets "$CHART" -n argocd -f "$TMP/root-values.yaml" >"$TMP/sets.yaml"
else
  # Before step 1.0a: plain files, and a list of the ones to deploy.
  only="$(yq -r '.applicationSets.include // ""' "$CHART/$ENVIRONMENT/bootstrap/values.yaml" | tr -d '{} ' | tr ',' '\n')"
  for file in "$CHART/$ENVIRONMENT"/applicationsets/*.yaml; do
    [[ -n "$only" ]] && ! grep -qxF "$(basename "$file")" <<<"$only" && continue
    echo ---; cat "$file"
  done >"$TMP/sets.yaml"
fi
if [[ -n "$ONLY" ]]; then cat "$TMP/sets.yaml"; exit 0; fi
rm -rf "${OUT:?}/apps" "$OUT/manifests"
mkdir -p "$OUT/apps" "$OUT/manifests"
OUT="$(cd "$OUT" && pwd)"
mv "$TMP/sets.yaml" "$OUT/applicationsets.yaml"

# --- the Applications -----------------------------------------------------
# Helm has the template engine of the ApplicationSet controller, with the same functions.
mkdir -p "$TMP/expand/templates"
printf 'apiVersion: v2\nname: expand\nversion: 0.0.0\n' >"$TMP/expand/Chart.yaml"
cat >"$TMP/expand/templates/apps.yaml" <<'TEMPLATE'
{{- range $set := .Values.sets }}
{{- if eq $set.kind "Application" }}
---
{{ $set | toJson }}
{{- end }}
{{- range $set.spec.generators }}
{{- range $element := .list.elements }}
{{- $patch := tpl $set.spec.templatePatch $element | fromYaml }}
{{- with $patch.Error }}{{ fail (printf "%s: %s" $element.name .) }}{{ end }}
{{- $app := mergeOverwrite (deepCopy $set.spec.template) $patch }}
{{- $_ := set $app.spec "project" (tpl $app.spec.project $element) }}
---
{{ $app | toJson }}
{{- end }}
{{- end }}
{{- end }}
TEMPLATE
yq ea -o json '[select(. != null)] | {"sets": .}' "$OUT/applicationsets.yaml" >"$TMP/sets.json"
helm template expand "$TMP/expand" -f "$TMP/sets.json" >"$TMP/apps.yaml"
while read -r app; do
  jq -S . <<<"$app" >"$OUT/apps/$(jq -r .metadata.name <<<"$app").json"
done < <(yq -o json -I 0 'select(. != null)' "$TMP/apps.yaml")

# --- their manifests ------------------------------------------------------
source_manifests() { # <application file> <index of the source> <work dir>
  local app="$1" work="$3" source path dir file name value
  local -a args=()
  source="$(jq -c "(.spec.sources // [.spec.source])[$2]" "$app")"
  path="$(jq -r '.path // ""' <<<"$source")"
  [[ -n "$path" ]] || return 0 # only values files
  dir="$ROOT/$path"
  [[ -d "$dir" ]] || die "$(basename "$app" .json): no folder $path"
  if [[ "$(jq 'has("directory")' <<<"$source")" == false && -f "$dir/Chart.yaml" ]]; then
    while read -r file; do args+=(-f "$ROOT/${file#\$values/}"); done < <(jq -r '.helm.valueFiles[]?' <<<"$source")
    jq -e '.helm.valuesObject' <<<"$source" >"$work/values.json" && args+=(-f "$work/values.json")
    while IFS=$'\t' read -r name value; do args+=(--set-string "$name=${value//,/\\,}"); done \
      < <(jq -r '.helm.parameters[]? | [.name, .value] | join("\t")' <<<"$source")
    for value in "${API_VERSIONS[@]}"; do args+=(--api-versions "$value"); done
    helm template "$(jq -r '.helm.releaseName // empty' <<<"$source" | grep . || jq -r .metadata.name "$app")" "$dir" \
      --namespace "$(jq -r .spec.destination.namespace "$app")" --include-crds --kube-version "$KUBE_VERSION" "${args[@]}"
  elif [[ -f "$dir/kustomization.yaml" ]]; then
    if jq -e '.kustomize' <<<"$source" >/dev/null; then
      # Argo CD puts these into the kustomization of its own checkout. Here: in a copy, next to the folder.
      work="$(mktemp -d "$(dirname "$TMP/repo/$path")/render.XXXXXX")"
      cp -R "$dir"/. "$work"
      yq -o json "$dir/kustomization.yaml" | jq --argjson new "$(jq -c .kustomize <<<"$source")" '
        .patches = (.patches // []) + ($new.patches // [])
        | .components = (.components // []) + ($new.components // [])
        | .images = ((.images // []) + [$new.images[]?
            | capture("^(?<name>[^=]+)=(?<newName>.+?)(@(?<digest>sha256:.+)|:(?<newTag>[^:/]+))$") | with_entries(select(.value))]
          | group_by(.name) | map(.[-1]))' >"$work/kustomization.yaml"
      dir="$work"
    fi
    kubectl kustomize "$dir" --load-restrictor LoadRestrictionsNone
  else
    value="$(jq -r '.directory.include // "*.yaml"' <<<"$source")"
    # {a,b}.yaml, as in Argo CD
    [[ "$value" != *"{"* ]] || { value="${value//\{/@(}"; value="${value//,/|}"; value="${value//\}/)}"; }
    file="$(find "$dir" -maxdepth 1 -type f ! -name kustomization.yaml | sort | while read -r name; do
      # shellcheck disable=SC2053
      [[ "${name##*/}" != $value ]] || echo "$name"; done)"
    [[ -n "$file" ]] || die "$(basename "$app" .json): no $path/$value"
    while read -r name; do echo ---; cat "$name"; done <<<"$file"
  fi
}

# For the kustomizations with overrides, with the shared bases that they include.
mkdir -p "$TMP/repo/infrastructure"
cp -R "$ROOT/infrastructure/products" "$ROOT/infrastructure/environments" "$TMP/repo/infrastructure/"

render_app() { # <application file>
  local app="$1" name work index
  name="$(basename "$app" .json)"
  work="$(mktemp -d "$TMP/app.XXXXXX")"
  for index in $(jq '(.spec.sources // [.spec.source]) | keys[]' "$app"); do
    source_manifests "$app" "$index" "$work" >"$work/$index.yaml" 2>"$work/error" || { { echo "  FAIL $name"; sed 's/^/    /' "$work/error"; } >&2; return 1; }
    yq -o json -I 0 'select(. != null)' "$work/$index.yaml"
  done | jq -cS . | sort >"$OUT/manifests/$name.json"
  [[ -s "$OUT/manifests/$name.json" ]] || { echo "  FAIL $name: no objects" >&2; return 1; }
}

running=0 failed=0
for app in "$OUT"/apps/*.json; do
  render_app "$app" & running=$((running + 1))
  if (( running >= $(nproc) )); then wait -n || failed=1; running=$((running - 1)); fi
done
while (( running )); do wait -n || failed=1; running=$((running - 1)); done
(( ! failed )) || die "$ENVIRONMENT: some Applications don't render."
echo "$ENVIRONMENT: $(find "$OUT/apps" -type f | wc -l) applications, $(cat "$OUT"/manifests/* | wc -l) objects in $OUT"
