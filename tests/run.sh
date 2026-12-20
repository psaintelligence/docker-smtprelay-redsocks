#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -n "${TEST_IMAGE:-}" ]]; then
  IMAGE="${TEST_IMAGE}"
  BUILD=false
else
  IMAGE="${IMAGE:-smtprelay-redsocks:test}"
  BUILD=true
fi

for arg in "$@"; do
  case "${arg}" in
    --no-build)
      BUILD=false
      ;;
    -h|--help)
      printf 'Usage: %s [--no-build]\n' "$0"
      printf '  TEST_IMAGE=<tag>  Pre-built Docker image tag to test (implies --no-build)\n'
      printf '  IMAGE=<tag>       Docker image tag to build/test (default: smtprelay-redsocks:test)\n'
      exit 0
      ;;
    *)
      printf 'Unknown argument: %s\n' "${arg}" >&2
      exit 2
      ;;
  esac
done

PASSED=0
FAILED=0

pass() {
  PASSED=$((PASSED + 1))
  printf '  PASS: %s\n' "$1"
}

fail() {
  FAILED=$((FAILED + 1))
  printf '  FAIL: %s\n' "$1" >&2
  if [[ -n "${2:-}" ]]; then
    printf '        %s\n' "$2" >&2
  fi
}

assert_eq() {
  local name="$1" actual="$2" expected="$3"
  if [[ "${actual}" == "${expected}" ]]; then
    pass "${name}"
  else
    fail "${name}" "expected=$(printf '%q' "${expected}") actual=$(printf '%q' "${actual}")"
  fi
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "${haystack}" == *"${needle}"* ]]; then
    pass "${name}"
  else
    fail "${name}" "expected output to contain $(printf '%q' "${needle}")"
  fi
}

if [[ "${BUILD}" == "true" ]]; then
  printf 'Building test image %s...\n' "${IMAGE}"
  commit_hash="$(git -C "${REPO_ROOT}" rev-parse --short HEAD 2>/dev/null || echo 'unknown')"
  build_date="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  docker build \
    --build-arg COMMIT_REF=test \
    --build-arg COMMIT_HASH="${commit_hash}" \
    --build-arg BUILD_DATE="${build_date}" \
    -t "${IMAGE}" \
    "${REPO_ROOT}"
fi

printf 'Running container tests against %s...\n' "${IMAGE}"

# 1. OCI labels
assert_eq "OCI label title" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.title"}}' "${IMAGE}")" \
  "Docker smtprelay with redsocks"
assert_eq "OCI label vendor" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.vendor"}}' "${IMAGE}")" \
  "PSA Intelligence"
assert_eq "OCI label licenses" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.licenses"}}' "${IMAGE}")" \
  "MIT"
assert_eq "OCI label source" \
  "$(docker inspect --format '{{index .Config.Labels "org.opencontainers.image.source"}}' "${IMAGE}")" \
  "https://github.com/psaintelligence/docker-smtprelay-redsocks"

# 2. Installed binaries and entrypoint permissions
out="$(docker run --rm --entrypoint /usr/local/bin/smtprelay "${IMAGE}" --version 2>&1)"
assert_contains "smtprelay binary runs --version" "${out,,}" "smtprelay"

out="$(docker run --rm --entrypoint redsocks "${IMAGE}" -v 2>&1)"
assert_contains "redsocks binary is installed" "${out,,}" "redsocks"

out="$(docker run --rm --entrypoint iptables "${IMAGE}" --version 2>&1)"
assert_contains "iptables is installed" "${out,,}" "iptables"

perms="$(docker run --rm --entrypoint stat "${IMAGE}" -c '%a' /entrypoint.sh)"
assert_eq "/entrypoint.sh has 0755 permissions" "${perms}" "755"

# 3. HEALTHCHECK metadata is present
hc="$(docker inspect --format '{{if .Config.Healthcheck}}{{.Config.Healthcheck.Test}}{{else}}none{{end}}' "${IMAGE}")"
if [[ "${hc}" != "none" ]]; then
  pass "HEALTHCHECK is configured"
else
  fail "HEALTHCHECK is configured" "expected Healthcheck to be set"
fi

# 4. Preflight check: fails cleanly without --cap-add=NET_ADMIN
set +e
out="$(docker run --rm -e REDSOCKS_TARGET_IP=127.0.0.1 "${IMAGE}" 2>&1)"
rc=$?
set -e
assert_eq "missing NET_ADMIN exits 1" "${rc}" "1"
assert_contains "missing NET_ADMIN prints clear error" "${out}" "--cap-add=NET_ADMIN"

# 5. Preflight check: fails cleanly when target TCP endpoint is unreachable
set +e
out="$(docker run --rm --cap-add=NET_ADMIN -e REDSOCKS_TARGET_IP=nonexistent.invalid -e REDSOCKS_TARGET_PORT=1080 "${IMAGE}" 2>&1)"
rc=$?
set -e
assert_eq "unreachable proxy target exits 1" "${rc}" "1"
assert_contains "unreachable proxy prints clear error" "${out}" "is unreachable"

# 6. Config rendering & validation (socks5, no auth, mode 0600)
val_default="$(docker run --rm -e REDSOCKS_VALIDATE_ONLY=1 -e REDSOCKS_TARGET_IP=127.0.0.1 --entrypoint bash "${IMAGE}" -c '/entrypoint.sh && stat -c "%a" /etc/redsocks.conf')"
assert_eq "default redsocks.conf validates and has mode 600" "${val_default}" "600"

# 7. Config rendering & validation (http-connect with special-char credentials)
if docker run --rm \
  -e REDSOCKS_VALIDATE_ONLY=1 \
  -e REDSOCKS_TARGET_IP=127.0.0.1 \
  -e REDSOCKS_TARGET_TYPE=http-connect \
  -e 'REDSOCKS_TARGET_USER=u"ser' \
  -e 'REDSOCKS_TARGET_PASS=p\ass$1' \
  "${IMAGE}" >/dev/null 2>&1; then
  pass "http-connect redsocks.conf with escaped special-char credentials validates"
else
  fail "http-connect redsocks.conf with escaped special-char credentials validates"
fi

printf '\nContainer tests: %d passed, %d failed\n' "${PASSED}" "${FAILED}"
[[ "${FAILED}" -eq 0 ]]
