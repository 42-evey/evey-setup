#!/bin/bash
# Every model name the installer can put in the agent config has to be a model_name in
# the LiteLLM config that setup.sh writes. LiteLLM rejects a name it does not have, so a
# brain choice, fallback or helper model outside that list is an agent that cannot answer.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test_helpers.sh"

CONFIGURE="${SCRIPT_DIR}/../configure.sh"
SERVICES="${SCRIPT_DIR}/../setup-services.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
STACK="$WORK/mystack"
REPO_COPY="$WORK/repo"
CHECKOUT_STATE="${SCRIPT_DIR}/../.setup-state"

# setup.sh --yes into a scratch dir. docker, git, df, ss, netstat and curl are stubs, as in
# test_noninteractive.sh, so nothing is cloned or started.
run_setup() {
  local mockb="$WORK/bin"
  mkdir -p "$mockb"
  cat >"$mockb/docker" <<'D'
#!/bin/sh
case "$1" in
  version) echo "24.1.0"; exit 0 ;;
  *) exit 0 ;;
esac
D
  cat >"$mockb/git" <<'G'
#!/bin/sh
if [ "$1" = "clone" ]; then
  tgt=""
  for a in "$@"; do tgt="$a"; done
  mkdir -p "$tgt" "$tgt/hermes_cli" "$tgt/.git" 2>/dev/null || true
fi
exit 0
G
  local c
  for c in df ss netstat curl; do printf '#!/bin/sh\nexit 0\n' > "$mockb/$c"; done
  chmod +x "$mockb"/*
  # setup.sh writes .setup-state beside itself, so it runs from a copy: a real checkout may
  # hold the user's own state file, and the suite must not write there.
  mkdir -p "$REPO_COPY"
  cp "${SCRIPT_DIR}/../setup.sh" "$REPO_COPY/"
  cp -R "${SCRIPT_DIR}/../lib" "${SCRIPT_DIR}/../templates" "$REPO_COPY/"
  ( PATH="$mockb:$PATH" YES=1 OPENROUTER_API_KEY=sk-foo \
      bash "$REPO_COPY/setup.sh" "$STACK" ) >/dev/null 2>&1 || true
}

# cksum of a file, or "absent"
state_sum() {
  if [ -f "$1" ]; then cksum < "$1"; else echo absent; fi
}

# model_name entries of a LiteLLM config (commented-out entries do not count)
litellm_models() {
  sed -n 's/^ *- model_name: *\([^ #]*\).*/\1/p' "$1"
}

# Every literal configure.sh can assign to BRAIN_MODEL (the custom choice is free text)
brain_choices() {
  sed -n 's/.*BRAIN_MODEL="\([^"$]*\)".*/\1/p' "$1" | sort -u
}

# fallback_model.model of an agent config
fallback_model() {
  awk '/^fallback_model:/{on=1; next} on && /^[^ #]/{exit} on && $1=="model:"{print $2; exit}' "$1"
}

# Every model the agent config names: model.default, and each model: / summary_model: value.
# A value may be quoted and may carry a trailing comment; an empty value names no model.
agent_models() {
  awk '
    /^[ \t]*(model|summary_model|default):/ {
      v = $0
      sub(/^[ \t]*[a-z_]+:[ \t]*/, "", v)
      q = substr(v, 1, 1)
      if (q == "\"" || q == "\047") {
        v = substr(v, 2)
        i = index(v, q)
        if (i > 0) v = substr(v, 1, i - 1)
      } else if (q == "#") {
        v = ""
      } else {
        sub(/[ \t]+#.*$/, "", v)
        sub(/[ \t]+$/, "", v)
      }
      if (v != "") print v
    }' "$1" | sort -u
}

in_litellm() {
  local m
  for m in $LITELLM_MODELS; do
    if [ "$m" = "$1" ]; then echo yes; return 0; fi
  done
  echo no
}

# Ollama models a LiteLLM config routes to (commented-out entries do not count)
ollama_routes() {
  sed -n 's/^ *model: *ollama\/\([^ #]*\).*/\1/p' "$1" | sort -u
}

# Models a script tells the user to pull
pull_hints() {
  sed -n 's/^ *echo .*ollama pull \([^ "]*\).*/\1/p' "$1" | sort -u
}

# The section of a LiteLLM config its fallbacks key sits under: "top" when it is a key of its
# own, beside model_list
fallbacks_section() {
  awk '
    /^[a-z_]+:/ { section = $1; sub(/:.*/, "", section) }
    /^fallbacks:/ { print "top"; exit }
    /^[ \t]+fallbacks:/ { print section; exit }' "$1"
}

# Every model a LiteLLM config's fallback chains name, the one that fails and the ones tried
fallback_names() {
  awk '
    /^[ \t]*fallbacks:/ { on = 1; next }
    on && /^[ \t]*$/ { next }
    on && /^[ \t]*-/ {
      line = $0
      sub(/^[ \t]*-[ \t]*/, "", line)
      gsub(/[][,:{}"]/, " ", line)
      n = split(line, parts, /[ \t]+/)
      for (i = 1; i <= n; i++) if (parts[i] != "") print parts[i]
      next
    }
    on { exit }' "$1" | sort -u
}

# in_list <word> <list>
in_list() {
  local m
  for m in $2; do
    if [ "$m" = "$1" ]; then echo yes; return 0; fi
  done
  echo no
}

STATE_BEFORE=$(state_sum "$CHECKOUT_STATE")
run_setup
STATE_AFTER=$(state_sum "$CHECKOUT_STATE")
# AGENT_CONFIG points test_agent_config_models at another agent config (a fixture).
AGENT_CONFIG="${AGENT_CONFIG:-$STACK/data/hermes/config.yaml}"
LITELLM_MODELS=""
if [ -f "$STACK/config/litellm.yaml" ]; then
  LITELLM_MODELS=$(litellm_models "$STACK/config/litellm.yaml")
fi

test_setup_wrote_configs() {
  assert_file_exists "$STACK/config/litellm.yaml" "setup --yes writes config/litellm.yaml"
  assert_file_exists "$STACK/data/hermes/config.yaml" "setup --yes writes data/hermes/config.yaml"
  assert_file_exists "$REPO_COPY/.setup-state" "setup wrote its state beside the copy it ran from"
  assert_eq "$STATE_BEFORE" "$STATE_AFTER" "the checkout's .setup-state is as it was"
  echo "  LiteLLM models: $(echo $LITELLM_MODELS)"
}

test_names_of_existing_installs() {
  # A config.yaml written by an earlier install may point at any of these.
  local n
  for n in brain fallback-large fallback-medium local; do
    assert_eq "yes" "$(in_litellm "$n")" "'$n' is still a LiteLLM model"
  done
}

test_brain_choices() {
  local choices n
  choices=$(brain_choices "$CONFIGURE")
  echo "  configure.sh brain choices: $(echo $choices)"
  assert_contains "brain" "$choices" "brain choices were read from configure.sh"
  for n in $choices; do
    assert_eq "yes" "$(in_litellm "$n")" "brain choice '$n' is a LiteLLM model"
  done
}

test_fallback_model() {
  local fb
  fb=$(fallback_model "$STACK/data/hermes/config.yaml" 2>/dev/null || true)
  assert_eq "yes" "$([ -n "$fb" ] && echo yes || echo no)" "the installed agent config has a fallback_model"
  assert_eq "yes" "$(in_litellm "$fb")" "fallback_model '$fb' is a LiteLLM model"
}

test_agent_config_models() {
  local names n
  names=$(agent_models "$AGENT_CONFIG" 2>/dev/null || true)
  echo "  models named by the installed agent config: $(echo $names)"
  assert_eq "yes" "$([ -n "$names" ] && echo yes || echo no)" "models were read from the agent config"
  for n in $names; do
    assert_eq "yes" "$(in_litellm "$n")" "agent config model '$n' is a LiteLLM model"
  done
}

test_agent_models_extraction() {
  # The extraction itself: quoted values and trailing comments count, empty values do not.
  local f="$WORK/agent-forms.yaml"
  cat >"$f" <<'Y'
model:
  default: "one"   # double quotes and a comment
fallback_model:
  model: 'two'
compression:
  summary_model: three # comment, no quotes
auxiliary:
  vision:
    model: ''
  web_extract:
    model: four
  # model: five
Y
  assert_eq "four one three two" "$(echo $(agent_models "$f"))" "quoted values and trailing comments are read"
}

test_pull_hints() {
  # The models setup-services.sh says to pull are the ones LiteLLM routes to Ollama.
  local routes hints m
  routes=$(ollama_routes "$STACK/config/litellm.yaml" 2>/dev/null || true)
  hints=$(pull_hints "$SERVICES")
  echo "  Ollama models LiteLLM routes to: $(echo $routes)"
  echo "  models setup-services.sh says to pull: $(echo $hints)"
  assert_eq "yes" "$([ -n "$routes" ] && echo yes || echo no)" "Ollama routes were read from config/litellm.yaml"
  for m in $routes; do
    assert_eq "yes" "$(in_list "$m" "$hints")" "setup-services.sh says to pull '$m'"
  done
  for m in $hints; do
    assert_eq "yes" "$(in_list "$m" "$routes")" "pull hint '$m' is a model LiteLLM routes to"
  done
}

test_fallbacks_where_litellm_reads_them() {
  # LiteLLM's documentation places fallbacks under router_settings or litellm_settings. A key
  # of its own beside model_list is none of the sections the proxy reads, so chains written
  # there are never tried.
  local f="$STACK/config/litellm.yaml" where names m
  where=$(fallbacks_section "$f" 2>/dev/null || true)
  names=$(fallback_names "$f" 2>/dev/null || true)
  echo "  fallbacks sit under: ${where:-nothing}; models in the chains: $(echo $names)"
  assert_eq "yes" "$(in_list "${where:-none}" "router_settings litellm_settings")" "the generated config's fallbacks sit under router_settings or litellm_settings"
  assert_eq "yes" "$([ -n "$names" ] && echo yes || echo no)" "the fallback chains were read"
  for m in $names; do
    assert_eq "yes" "$(in_litellm "$m")" "fallback chain model '$m' is a LiteLLM model"
  done
}

test_template_fallbacks() {
  # The reference template is what a user copies from, so it is held to the same two rules.
  local f="${SCRIPT_DIR}/../templates/litellm.yaml" where names models m
  where=$(fallbacks_section "$f")
  names=$(fallback_names "$f")
  models=$(litellm_models "$f")
  echo "  template fallbacks sit under: ${where:-nothing}; models in the chains: $(echo $names)"
  assert_eq "yes" "$(in_list "${where:-none}" "router_settings litellm_settings")" "the template's fallbacks sit under router_settings or litellm_settings"
  for m in $names; do
    assert_eq "yes" "$(in_list "$m" "$models")" "template fallback chain model '$m' is a model the template defines"
  done
}

run_test "setup writes both configs" test_setup_wrote_configs
run_test "names existing installs use" test_names_of_existing_installs
run_test "configure.sh brain choices" test_brain_choices
run_test "fallback_model" test_fallback_model
run_test "agent config model extraction" test_agent_models_extraction
run_test "models in the agent config" test_agent_config_models
run_test "pull hints" test_pull_hints
run_test "fallbacks where LiteLLM reads them" test_fallbacks_where_litellm_reads_them
run_test "template fallbacks" test_template_fallbacks

finish_tests
