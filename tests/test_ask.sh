#!/bin/bash
# ask() is how every interactive prompt reads its answer. It has to return success for a
# typed answer as well as for Enter: the scripts run under set -e, so a failing ask ends
# the script, and configure.sh asks again on failure and loses the first answer.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test_helpers.sh"

COMMON="${SCRIPT_DIR}/../lib/common.sh"

# Call ask or safe_ask with one line on stdin; print "<status> <REPLY>".
ask_with() {
  printf '%s\n' "$2" | COMMON="$COMMON" FN="$1" YES=0 NON_INTERACTIVE=0 bash -c '
    source "$COMMON"
    st=0
    "$FN" "question" "dflt" >/dev/null || st=$?
    echo "$st $REPLY"
  '
}

test_ask_status() {
  assert_eq "0 typed" "$(ask_with ask typed)" "ask: a typed answer comes back with status 0"
  assert_eq "0 dflt" "$(ask_with ask "")" "ask: Enter gives the default with status 0"
  assert_eq "0 typed" "$(ask_with safe_ask typed)" "safe_ask: a typed answer comes back with status 0"
}

test_ask_under_set_e() {
  local out
  out=$(printf 'typed\n' | COMMON="$COMMON" YES=0 NON_INTERACTIVE=0 bash -c '
    set -e
    source "$COMMON"
    safe_ask "question" "dflt" >/dev/null
    echo "still running: $REPLY"
  ' || true)
  assert_eq "still running: typed" "$out" "a script under set -e survives a typed answer"
}

run_test "ask return status" test_ask_status
run_test "ask under set -e" test_ask_under_set_e

finish_tests
