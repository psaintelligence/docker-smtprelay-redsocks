#!/bin/bash

set -e

export REDSOCKS_TARGET_IP="${REDSOCKS_TARGET_IP:-socks-proxy}"
export REDSOCKS_TARGET_PORT="${REDSOCKS_TARGET_PORT:-1080}"
export REDSOCKS_TARGET_TYPE="${REDSOCKS_TARGET_TYPE:-socks5}"

stderr() {
    echo "$@" >&2
}

# Test the redsocks target exists and is reachable
if ! ping -c 1 -W 5 ${REDSOCKS_TARGET_IP} >/dev/null 2>&1; then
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
iptables -t nat -C OUTPUT -p tcp --dport 25  -j REDIRECT --to-port 1080 2>/dev/null || iptables -t nat -A OUTPUT -p tcp --dport 25  -j REDIRECT --to-port 1080
iptables -t nat -C OUTPUT -p tcp --dport 465 -j REDIRECT --to-port 1080 2>/dev/null || iptables -t nat -A OUTPUT -p tcp --dport 465 -j REDIRECT --to-port 1080
iptables -t nat -C OUTPUT -p tcp --dport 587 -j REDIRECT --to-port 1080 2>/dev/null || iptables -t nat -A OUTPUT -p tcp --dport 587 -j REDIRECT --to-port 1080

# Build optional auth block for redsocks config (only if credentials provided)
if [ -n "${REDSOCKS_TARGET_USER:-}" ] && [ -n "${REDSOCKS_TARGET_PASS:-}" ]; then
    export REDSOCKS_AUTH_BLOCK="    login = \"${REDSOCKS_TARGET_USER}\";
    password = \"${REDSOCKS_TARGET_PASS}\";"
else
    export REDSOCKS_AUTH_BLOCK=""
fi

# Create /etc/redsocks.conf from template (whitelist vars to avoid expanding
# credentials or other env vars that may contain shell-special characters)
envsubst '${REDSOCKS_TARGET_IP} ${REDSOCKS_TARGET_PORT} ${REDSOCKS_TARGET_TYPE} ${REDSOCKS_AUTH_BLOCK}' \
    < /etc/redsocks-template.conf > /etc/redsocks.conf
redsocks &
__REDSOCKS_PID=$!

# Start smtprelay in background
/usr/local/bin/smtprelay "${@}" &
__SMTPRELAY_PID=$!

# Catch either background process going to exit; propagate signals to children
# with conventional exit codes (128 + signal number). `|| true` guards against
# set -e firing when the target PID is already dead.
trap 'kill -TERM $__REDSOCKS_PID $__SMTPRELAY_PID 2>/dev/null || true; wait || true; exit 143' SIGTERM
trap 'kill -INT  $__REDSOCKS_PID $__SMTPRELAY_PID 2>/dev/null || true; wait || true; exit 130' SIGINT
# A background process exited — stop the survivor, reap it, and propagate
# that process's exit code (already-included signal offset if signal-killed).
# `|| true` on kill/wait prevents set -e from masking the real exit code
# when the survivor is already dead.
__exit_code=0
wait -n || __exit_code=$?
kill -TERM $__REDSOCKS_PID $__SMTPRELAY_PID 2>/dev/null || true
wait 2>/dev/null || true
exit $__exit_code
