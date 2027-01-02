#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Tests of scripts/lib/settings.sh: which file wins, and what is an error. No cluster needed. CI runs them (render.yml).
#   scripts/lib/tests/settings_test.sh
# ---------------------------------------------------------------------------
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
LIB="$ROOT/scripts/lib/settings.sh"
unset SETTINGS_FILE SETTINGS_MERGED SETTINGS_ENVIRONMENT
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
failed=0

# expect <name> <expected output> <command>...
expect() {
  local name="$1" want="$2" got; shift 2
  got="$("$@" 2>&1)"
  if [[ "$got" == "$want" ]]; then echo "ok: $name"; else echo "FAILED: $name: '$want' expected, but: $got"; failed=1; fi
}
# refuses <name> <text of the error> <command>...
refuses() {
  local name="$1" want="$2" got; shift 2
  if got="$("$@" 2>&1)"; then echo "FAILED: $name: no error, but: $got"; failed=1
  elif [[ "$got" != *"$want"* ]]; then echo "FAILED: $name: '$want' expected in: $got"; failed=1
  else echo "ok: $name"; fi
}
json() { yq -o json -I0 'sort_keys(..)' "$@"; } # without comments and style
all() { local text; text="$(kind "$1" settings)" && json <<<"$text"; }
without_domain() { yq 'del(.global.settings.domain)' | json; }
kind() { env SETTINGS_FILE="$1" "$LIB" "${@:2}"; }
dev() { env SETTINGS_ENVIRONMENT=dev SETTINGS_FILE="$1" "$LIB" "${@:2}"; }

defaults="$("$LIB" settings)"
echo '{global: {settings: {domain: lab.example.test}}}' >"$TMP/domain.yaml"
echo '{global: {settings: {domian: lab.example.test}}}' >"$TMP/unknown.yaml"
echo '{domain: lab.example.test}' >"$TMP/level.yaml"
echo '# nothing yet' >"$TMP/empty.yaml"
echo '{applicationSets: {products: [kagent]}}' >"$TMP/list.yaml"
echo '{applicationSets: {products: [kafka, polaris]}}' >"$TMP/list2.yaml"
echo '{global: {settings: {models: {default: openai}}}}' >"$TMP/openai.yaml"
echo '{global: {settings: {models: {openia: gpt-5.5}}}}' >"$TMP/unknown-model.yaml"
echo '{applicationSets: {product: [kagent]}}' >"$TMP/unknown-list.yaml"
echo '{global: {settings: {clickhouse: {people: [{name: ann, admin: true}, {name: bob}]}}}}' >"$TMP/people.yaml"
echo '{global: {settings: {clickhouse: {people: [{name: ann}, {name: bob, role: admin}]}}}}' >"$TMP/unknown-person.yaml"
yq '.global.settings.domain = "full.example.test"' <<<"$defaults" >"$TMP/complete.yaml"

people() { kind "$1" settings | yq '[.global.settings.clickhouse.people[].name] | join(",")'; }
others() { kind "$TMP/domain.yaml" settings | without_domain; }

expect "kind works without a file" "$(yq .global.settings.domain "$ROOT/infrastructure/environments/kind/settings.yaml")" "$LIB" setting domain
expect "a file with only a domain changes the domain" lab.example.test kind "$TMP/domain.yaml" setting domain
expect "and nothing else" "$(without_domain <<<"$defaults")" others
expect "a complete file works" "$(json "$TMP/complete.yaml")" all "$TMP/complete.yaml"
expect "a file with only comments changes nothing" "$(json <<<"$defaults")" all "$TMP/empty.yaml"
refuses "an unknown setting" "global.settings.domian" kind "$TMP/unknown.yaml" setting domain
refuses "a setting on the wrong level" "doesn't exist: domain" kind "$TMP/level.yaml" setting domain
refuses "an unknown setting below models" "global.settings.models.openia" kind "$TMP/unknown-model.yaml" setting domain
refuses "an unknown key of applicationSets" "applicationSets.product" kind "$TMP/unknown-list.yaml" setting domain
expect "a list of people" "ann,bob" people "$TMP/people.yaml"
refuses "an unknown key inside of a list" "global.settings.clickhouse.people.items.role" kind "$TMP/unknown-person.yaml" setting domain
refuses "a file that isn't there" "there is no file" kind "$TMP/missing.yaml" setting domain
refuses "dev takes no missing setting from its template" "no global.settings.namePrefix" dev "$TMP/domain.yaml" setting namePrefix
refuses "dev without the AWS account" "no global.settings.aws.accountId" dev "$TMP/domain.yaml" setting aws.accountId
expect "dev takes what its file has" lab.example.test dev "$TMP/domain.yaml" setting domain
refuses "dev with a file that isn't there" "there is no file" dev "$TMP/missing.yaml" setting domain

models="$ROOT/infrastructure/environments/values.yaml"
expect "a file without models has the public defaults" "$(yq .settings.models.default "$models")" kind "$TMP/domain.yaml" setting models.default
expect "dev has them too" "$(yq .settings.models.anthropic "$models")" dev "$TMP/domain.yaml" setting models.anthropic
expect "another default provider" openai kind "$TMP/openai.yaml" setting models.default
expect "and every model stays" "$(yq .settings.models.openai "$models")" kind "$TMP/openai.yaml" setting models.openai

# A list replaces the default list. The defaults have none today, so this test has a default file of its own.
copy="$TMP/repo"; mkdir -p "$copy/scripts/lib" "$copy/infrastructure/environments/kind"
cp "$LIB" "$copy/scripts/lib/"; cp -R "$ROOT/infrastructure/bootstrap" "$copy/infrastructure/"
cp "$TMP/list.yaml" "$copy/infrastructure/environments/kind/settings.yaml"
expect "a list replaces the default list" "kafka,polaris" \
  bash -c 'SETTINGS_FILE="$1" "$2" settings | yq ".applicationSets.products | join(\",\")"' _ "$TMP/list2.yaml" "$copy/scripts/lib/settings.sh"

[[ "$failed" == 0 ]] || exit 1
echo "All tests of the settings passed."
