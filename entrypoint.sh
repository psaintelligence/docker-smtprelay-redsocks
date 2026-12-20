#!/usr/bin/env bash

set -euo pipefail

export REDSOCKS_TARGET_IP="${REDSOCKS_TARGET_IP:-socks-proxy}"
export REDSOCKS_TARGET_PORT="${REDSOCKS_TARGET_PORT:-1080}"
export REDSOCKS_TARGET_TYPE="${REDSOCKS_TARGET_TYPE:-socks5}"

stderr() {
  echo "$@" >&2
}

# Test the redsocks target exists and is reachable
if ! ping -c 1 -W 5 "${REDSOCKS_TARGET_IP}" >/dev/null 2>&1; then
  stderr "ERROR: Redsocks target host \"${REDSOCKS_TARGET_IP}\" is unreachable"
  exit 1
fi

# Test that NET_ADMIN capability is available
if ip link add test_dummy type dummy 2>/dev/null; then
  ip link delete test_dummy
else
  stderr "ERROR: Container requires --cap-add=NET_ADMIN to manage iptables."
  exit 1
fi

# Apply iptables redirect on outbound SMTP protocols (idempotent on restart)
for port in 25 465 587; do
  iptables -t nat -C OUTPUT -p tcp --dport "${port}" -j REDIRECT --to-port 1080 2>/dev/null \
    || iptables -t nat -A OUTPUT -p tcp --dport "${port}" -j REDIRECT --to-port 1080
done

# Build optional auth block for redsocks config (only if credentials provided)
if [[ -n "${REDSOCKS_TARGET_USER:-}" && -n "${REDSOCKS_TARGET_PASS:-}" ]]; then
  export REDSOCKS_AUTH_BLOCK="    login = \"${REDSOCKS_TARGET_USER}\";
    password = \"${REDSOCKS_TARGET_PASS}\";"
else
  export REDSOCKS_AUTH_BLOCK=""
fi

# Create /etc/redsocks.conf from template (whitelist vars to avoid expanding
# credentials or other env vars that may contain shell-special characters)
# shellcheck disable=SC2016
envsubst '${REDSOCKS_TARGET_IP} ${REDSOCKS_TARGET_PORT} ${REDSOCKS_TARGET_TYPE} ${REDSOCKS_AUTH_BLOCK}' \
  < /etc/redsocks-template.conf > /etc/redsocks.conf

redsocks &
__REDSOCKS_PID=$!

# Start smtprelay in background
/usr/local/bin/smtprelay "$@" &
__SMTPRELAY_PID=$!

# Invoked via SIGTERM/SIGINT traps below
# shellcheck disable=SC2329
shutdown_children() {
  local sig="$1" code="$2"
  kill "-${sig}" "${__REDSOCKS_PID}" "${__SMTPRELAY_PID}" 2>/dev/null || true
  wait 2>/dev/null || true
  exit "${code}"
}

trap 'shutdown_children TERM 143' SIGTERM
trap 'shutdown_children INT 130' SIGINT

# Wait for either background process to exit; stop the survivor and propagate exit code
__exit_code=0
wait -n || __exit_code=$?
kill -TERM "${__REDSOCKS_PID}" "${__SMTPRELAY_PID}" 2>/dev/null || true
wait 2>/dev/null || true
exit "${__exit_code}"
