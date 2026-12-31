# shellcheck shell=bash
# ---------------------------------------------------------------------------
# The versions of kgateway and the Gateway API, for the scripts that install them:
# kind/scripts/deploy-kgateway.sh and scripts/aws/deploy-prereqs.sh. Source it.
# ---------------------------------------------------------------------------
# shellcheck disable=SC2034 # used by the scripts that source this
KGATEWAY_VERSION="${KGATEWAY_VERSION:-v2.5.2}"
# shellcheck disable=SC2034
GATEWAY_API_VERSION="${GATEWAY_API_VERSION:-v1.4.1}"
