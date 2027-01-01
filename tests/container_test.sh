#!/usr/bin/env bash
# Checks the built image, not just the Python code inside it.
# Usage: tests/container_test.sh <image>
set -euo pipefail

image="$1"

fail() { echo "FAIL: $1" >&2; exit 1; }

uid=$(docker run --rm --entrypoint id "$image" -u)
[ "$uid" != "0" ] || fail "the container runs as root"
echo "ok: runs as uid $uid, not root"

for tool in pytest bandit; do
  if docker run --rm --entrypoint python "$image" -c "import $tool" 2>/dev/null; then
    fail "$tool is installed in the image"
  fi
done
echo "ok: no test tools in the image"

# Started with no Linux capabilities and a read-only disk, so the app can't quietly start needing them.
container=$(docker run -d --cap-drop ALL --security-opt no-new-privileges \
  --read-only --tmpfs /tmp -p 127.0.0.1::5000 "$image")
trap 'docker rm -f "$container" >/dev/null' EXIT
address=$(docker port "$container" 5000/tcp)

if ! curl --fail --silent --show-error --retry 15 --retry-delay 1 --retry-all-errors "http://$address/health"; then
  docker logs "$container" >&2
  fail "/health did not answer"
fi
echo "ok: /health answers"

status=$(curl --silent --output /dev/null --write-out '%{http_code}' "http://$address/admin")
[ "$status" = "404" ] || fail "/admin returned $status, expected 404"
logs=$(docker logs "$container" 2>&1)
grep -q '"event": "not_found"' <<<"$logs" || fail "the 404 was not logged"
echo "ok: a probe is logged for Sentinel"
