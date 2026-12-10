#!/bin/bash
# The agent reaches the stack's services by compose service name. Every URL the agent is
# given has to name a service of the same tier and a port that service listens on. And a
# tier that runs Ollama or ntfy has to tell the agent where it is: the plugins that use
# them (memory-consolidate; watchdog and digest) have no built-in address.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/test_helpers.sh"

# Variable the agent gets = the service it points at, in every tier that runs that service.
EXPECTED="OLLAMA_URL=hermes-ollama NTFY_URL=hermes-ntfy"

has_word() {
  local w
  for w in $2; do
    if [ "$w" = "$1" ]; then echo yes; return 0; fi
  done
  echo no
}

# Names of the services a compose file defines.
service_names() {
  awk '/^services:/{on=1; next} on && /^[^ #]/{exit} on && /^  [A-Za-z0-9_-]+:/{sub(/:.*/,""); sub(/^ +/,""); print}' "$1"
}

# Print the block of one service.
service_block() {
  awk -v key="  $2:" '$0 == key {on=1; next} on && (/^  [^ #]/ || /^[^ #]/) {exit} on' "$1"
}

# Ports a service listens on: the container side of its published ports.
service_ports() {
  service_block "$1" "$2" | sed -n 's|^ *- "\{0,1\}[0-9.:]*:\([0-9][0-9]*\)"\{0,1\} *$|\1|p'
}

# "VAR host:port" for every http:// value in the agent's environment.
agent_urls() {
  service_block "$1" hermes-agent | sed -n 's|^ *\([A-Z][A-Z0-9_]*\): *"\{0,1\}http://\([^/" ]*\)[^" ]*"\{0,1\} *$|\1 \2|p'
}

check_tier() {
  local f="$1" tier names var hostport host port pair svc got
  tier=$(basename "$f")
  names=$(service_names "$f")

  while read -r var hostport; do
    [ -n "$var" ] || continue
    host="${hostport%%:*}"
    port="${hostport#*:}"
    if [ "$port" = "$hostport" ]; then port=80; fi
    assert_eq "yes" "$(has_word "$host" "$names")" "$tier: $var names a service of this tier ($host)"
    assert_eq "yes" "$(has_word "$port" "$(service_ports "$f" "$host")")" "$tier: $host listens on the port $var uses ($port)"
  done <<< "$(agent_urls "$f")"

  for pair in $EXPECTED; do
    var="${pair%%=*}"
    svc="${pair#*=}"
    got=$(agent_urls "$f" | awk -v v="$var" '$1 == v {print $2}')
    if [ "$(has_word "$svc" "$names")" = "yes" ]; then
      assert_eq "$svc" "${got%%:*}" "$tier: runs $svc, so the agent gets $var"
    else
      assert_eq "" "$got" "$tier: has no $svc, so $var is not set"
    fi
  done
}

for f in "${SCRIPT_DIR}"/../templates/docker-compose.*.yml; do
  run_test "$(basename "$f")" check_tier "$f"
done

finish_tests
