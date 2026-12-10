#!/bin/bash
# configure.sh writes the chosen brain name into the agent config. LiteLLM rejects a name
# its config does not define, and a stack installed before setup.sh wrote the full model
# list has only four. The wizard has to say so at the choice, name what the file has, and
# then carry on exactly as before.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test_helpers.sh"

CONFIGURE="${SCRIPT_DIR}/../configure.sh"
SETUP="${SCRIPT_DIR}/../setup.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The LiteLLM config every install got before the model list grew.
cat > "$WORK/four.yaml" <<'Y'
model_list:
  - model_name: brain
    litellm_params:
      model: openrouter/xiaomi/mimo-v2-pro
  - model_name: fallback-large
    litellm_params:
      model: openrouter/nvidia/llama-3.1-nemotron-ultra-253b:free
  - model_name: fallback-medium
    litellm_params:
      model: openrouter/meta-llama/llama-3.3-70b-instruct:free
  - model_name: local
    litellm_params:
      model: ollama/hermes3:8b
Y

# The LiteLLM config setup.sh writes today (nine names), cut out of the script.
sed -n "/<< 'LMEOF'\$/,/^LMEOF\$/p" "$SETUP" | sed '1d;$d' > "$WORK/full.yaml"

# A stack dir with just what configure.sh reads and writes. $1 name, $2 its litellm.yaml.
make_stack() {
  local d="$WORK/$1"
  mkdir -p "$d/config" "$d/data/hermes" "$d/scripts"
  cp "$2" "$d/config/litellm.yaml"
  cp "${SCRIPT_DIR}/../templates/config.yaml" "$d/data/hermes/config.yaml"
  : > "$d/.env"
  echo "$d"
}

# Run the wizard on a stack with the given answers on stdin (one per line); every later
# prompt gets an empty line, which takes its default. Prints the output, then EXIT:<code>.
run_configure() {
  local d="$1" answers="$2"
  printf '%b\n\n\n\n\n\n\n\n\n\n' "$answers" | YES=0 NON_INTERACTIVE=0 bash "$CONFIGURE" "$d" 2>&1
  echo "EXIT:${PIPESTATUS[1]}"
}

brain_in_config() {
  awk '/^model:/{on=1; next} on && /^[^ #]/{exit} on && $1=="default:"{print $2; exit}' "$1/data/hermes/config.yaml"
}

test_fixtures() {
  assert_eq "4" "$(grep -c '^ *- model_name:' "$WORK/four.yaml" || true)" "the old install's litellm.yaml has four names"
  assert_eq "9" "$(grep -c '^ *- model_name:' "$WORK/full.yaml" || true)" "the litellm.yaml cut out of setup.sh has nine names"
}

test_missing_name_warns_and_continues() {
  local d out
  d=$(make_stack old-pick2 "$WORK/four.yaml")
  out=$(run_configure "$d" "2")
  assert_contains "'nemotron-free' is not defined in" "$out" "four-name file, choice 2: warns that nemotron-free is not defined"
  assert_contains "brain fallback-large fallback-medium local" "$out" "the warning lists the names the file has"
  assert_contains "Re-running setup.sh writes the full model list" "$out" "the warning says setup.sh writes the full list"
  assert_contains "Configuration Complete" "$out" "the wizard still runs to the end"
  assert_contains "EXIT:0" "$out" "exit code is still 0"
  assert_eq "nemotron-free" "$(brain_in_config "$d")" "the choice is still written to the agent config"
}

test_known_name_is_silent() {
  local d out
  d=$(make_stack new-pick2 "$WORK/full.yaml")
  out=$(run_configure "$d" "2")
  assert_not_contains "is not defined in" "$out" "nine-name file, choice 2: no warning"
  assert_contains "EXIT:0" "$out" "exit code is 0"
  assert_eq "nemotron-free" "$(brain_in_config "$d")" "the choice is written to the agent config"

  d=$(make_stack old-pick1 "$WORK/four.yaml")
  out=$(run_configure "$d" "1")
  assert_not_contains "is not defined in" "$out" "four-name file, choice 1 (brain): no warning"
}

test_custom_name() {
  local d out
  d=$(make_stack new-custom "$WORK/full.yaml")
  out=$(run_configure "$d" "6\nmy-own-model")
  assert_contains "'my-own-model' is not defined in" "$out" "nine-name file, custom name it lacks: warns"
  assert_eq "my-own-model" "$(brain_in_config "$d")" "the custom name is still written"
}

run_test "fixtures" test_fixtures
run_test "a name the stack lacks" test_missing_name_warns_and_continues
run_test "a name the stack has" test_known_name_is_silent
run_test "custom name" test_custom_name

finish_tests
