# shellcheck shell=bash
# ---------------------------------------------------------------------------
# Sourced by the scripts that take the API keys of the models on kind: kind/scripts/quickstart.sh, deploy-kagent.sh.
#
#   without_model_keys <key name>...   what doesn't work without these: ANTHROPIC_API_KEY, OPENAI_API_KEY
#
# Every key is optional. Needs `setting` (settings.sh).
# ---------------------------------------------------------------------------
without_model_keys() {
  local default key agents="Agents without a provider of their own (default-model-config, shared-default)"
  default="$(setting models.default)" || return 1
  for key in "$@"; do
    case "$key" in
      ANTHROPIC_API_KEY)
        echo "No $key: agents with the model shared-anthropic get no answer."
        [[ "$default" != anthropic ]] || echo "  $agents don't either: the setting models.default is anthropic." ;;
      OPENAI_API_KEY)
        echo "No $key: agents with the model shared-openai, OpenSearch's RAG and agentgateway's OpenAI route get no answer."
        [[ "$default" != openai ]] || echo "  $agents don't either: the setting models.default is openai." ;;
    esac
  done
}
