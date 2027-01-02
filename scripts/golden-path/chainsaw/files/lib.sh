# shellcheck shell=bash
# For chainsaw.sh and the scripts of the tests. WORK, FILES, DOMAIN and PLATFORM come from chainsaw.sh.
set -euo pipefail
into() { # <namespace>: what is on stdin, as Argo CD applies it: this is only the namespace of an object that doesn't name one
  local config; config="$(mktemp "$WORK/kubeconfig.XXXXXX")"
  kubectl config view --raw --minify >"$config"
  kubectl --kubeconfig "$config" config set-context --current --namespace "$1" >/dev/null
  kubectl --kubeconfig "$config" apply --server-side --force-conflicts -f - >/dev/null
}
unit() { # <release> <chart> <namespace>, and the values on stdin: as Argo CD deploys it
  helm template "$1" "$WORK/packages/$2"-*.tgz -n "$3" --set-json "global.platform=$PLATFORM" -f - | into "$3"
}
program() { python3 -c 'import json, sys; print(json.dumps(open(sys.argv[1]).read()))' "$FILES/server.py"; } # as a value
client() { kubectl -n ate-system exec caller -- python3 /files/client.py "$@" 2>&1 | tail -1; }
# <namespace>/<pod> <host>: can that pod connect? neighbour is in the same namespace as the programs, and keycloak in one of the platform.
from() { kubectl -n "${1%/*}" exec "${1#*/}" -- python3 /files/client.py open "$2" 8080 2>&1 | tail -1; }
# <what> <expected> <command>...: until it says that. A rule of a gateway takes a moment.
says() {
  local what="$1" expected="$2" got="" _; shift 2
  for _ in $(seq 1 30); do
    got="$("$@" || true)"
    if [[ "$got" == "$expected" ]]; then echo "ok    $what: $got"; return; fi
    sleep 2
  done
  echo "FAIL  $what: $got, and not $expected"; return 1
}
