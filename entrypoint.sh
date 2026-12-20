#!/usr/bin/env bash

set -euo pipefail

export REDSOCKS_TARGET_IP="${REDSOCKS_TARGET_IP:-socks-proxy}"
export REDSOCKS_TARGET_PORT="${REDSOCKS_TARGET_PORT:-1080}"
export REDSOCKS_TARGET_TYPE="${REDSOCKS_TARGET_TYPE:-socks5}"

stderr() {
  echo "$@" >&2
}

escape_redsocks_str() {
  local val="$1"
  val="${val//\\/\\\\}"
  val="${val//\"/\\\"}"
  printf '%s' "${val}"
}

render_redsocks_conf() {
  # Build optional auth block for redsocks config (only if credentials provided)
  if [[ -n "${REDSOCKS_TARGET_USER:-}" && -n "${REDSOCKS_TARGET_PASS:-}" ]]; then
    local escaped_user escaped_pass
    escaped_user="$(escape_redsocks_str "${REDSOCKS_TARGET_USER}")"
    escaped_pass="$(escape_redsocks_str "${REDSOCKS_TARGET_PASS}")"
    export REDSOCKS_AUTH_BLOCK="    login = \"${escaped_user}\";
    password = \"${escaped_pass}\";"
  else
    export REDSOCKS_AUTH_BLOCK=""
  fi

  # Write /etc/redsocks.conf with 0600 permissions so plaintext credentials are not world-readable
  install -m 0600 /dev/null /etc/redsocks.conf
  # Whitelist vars to avoid expanding credentials or other env vars containing shell-special characters
  # shellcheck disable=SC2016
  envsubst '${REDSOCKS_TARGET_IP} ${REDSOCKS_TARGET_PORT} ${REDSOCKS_TARGET_TYPE} ${REDSOCKS_AUTH_BLOCK}' \
    < /etc/redsocks-template.conf > /etc/redsocks.conf
}

if [[ "${REDSOCKS_VALIDATE_ONLY:-0}" == "1" ]]; then
  render_redsocks_conf
  exec redsocks -t -c /etc/redsocks.conf
fi

# Test that NET_ADMIN capability is available before network preflight
if ip link add test_dummy type dummy 2>/dev/null; then
  ip link delete test_dummy
else
  stderr "ERROR: Container requires --cap-add=NET_ADMIN to manage iptables."
  exit 1
fi

# Test the redsocks proxy TCP port is reachable (set REDSOCKS_SKIP_PREFLIGHT=1 to skip)
if [[ "${REDSOCKS_SKIP_PREFLIGHT:-0}" != "1" ]]; then
  # shellcheck disable=SC2016
  if ! timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/$2"' _ "${REDSOCKS_TARGET_IP}" "${REDSOCKS_TARGET_PORT}" 2>/dev/null; then
    stderr "ERROR: Redsocks target ${REDSOCKS_TARGET_IP}:${REDSOCKS_TARGET_PORT} is unreachable"
    exit 1
  fi
fi

# Apply iptables redirect on outbound SMTP protocols (idempotent; excludes loopback and redsocks UID)
for port in 25 465 587; do
  iptables -t nat -C OUTPUT -p tcp ! -d 127.0.0.0/8 -m owner ! --uid-owner redsocks --dport "${port}" -j REDIRECT --to-port 1080 2>/dev/null \
    || iptables -t nat -A OUTPUT -p tcp ! -d 127.0.0.0/8 -m owner ! --uid-owner redsocks --dport "${port}" -j REDIRECT --to-port 1080
done

render_redsocks_conf

redsocks &
__REDSOCKS_PID=$!

# Start smtprelay in background
/usr/local/bin/smtprelay "$@" &
__SMTPRELAY_PID=$!

# Invoked via SIGTERM/SIGINT traps below (SC2317 on ShellCheck <=0.10, SC2329 on >=0.11)
# shellcheck disable=SC2317,SC2329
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
