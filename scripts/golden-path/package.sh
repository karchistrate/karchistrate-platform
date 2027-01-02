#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Package the golden-path charts (infrastructure/charts/golden-path), each with the charts that it uses. Nothing is published.
#
# Usage:  scripts/golden-path/package.sh <folder> [<chart>...]     # default: all. One line per chart: its file
#
# In a tenant's unit, a file in the folder charts/ takes the place of the one in the registry: to try a chart that isn't published yet.
# Needs helm 3.8 or newer. Bash 3.2-safe (macOS).
# ---------------------------------------------------------------------------
set -euo pipefail
CHARTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../infrastructure/charts/golden-path" && pwd)"
[[ $# -ge 1 && "$1" != -* ]] || { sed -n '/^# Usage:/,/^# Needs/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2; exit 2; }
mkdir -p "$1"
OUT="$(cd "$1" && pwd)"; shift
[[ $# -gt 0 ]] || set -- platform-db platform-app platform-mcp platform-agent

# In a copy, and without what Helm has downloaded and locked here: two can run at once.
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK:?}"' EXIT
tar -C "$CHARTS" --exclude './*/charts' --exclude './*/Chart.lock' -cf - . | tar -C "$WORK" -xf -
build() { # <chart>: what it uses first
  local used
  while read -r used; do [[ -z "$used" ]] || build "$used"; done < <(sed -n 's#.*repository: "file://\.\./\([a-z-]*\)".*#\1#p' "$WORK/$1/Chart.yaml")
  [[ -d "$WORK/$1/charts" ]] || ! grep -q '^dependencies:' "$WORK/$1/Chart.yaml" || helm dependency update "$WORK/$1" >/dev/null
}
for chart in "$@"; do
  [[ -f "$WORK/$chart/Chart.yaml" ]] || { echo "Error: there is no chart $chart in $CHARTS" >&2; exit 1; }
  build "$chart"
  helm package "$WORK/$chart" -d "$OUT" | sed -n 's/^Successfully packaged chart and saved it to: //p'
done
