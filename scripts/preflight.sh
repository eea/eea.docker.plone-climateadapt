#!/usr/bin/env bash
# Pre-flight check for a new eeacms/eea.docker.plone-climateadapt tag.
#
# Run this BEFORE the image reaches production. It is the check that would have
# caught both build traps of 2026-12-09:
#
#   - a new tag shipping the previous build's add-on code (v11.0.97, v11.0.98)
#   - a cache-busted rebuild walking dependencies onto Plone 6.2/7 packages and
#     crashing Zope at zcml load (v11.0.99)
#   - a change that only breaks under the read-only root filesystem production
#     runs with (v11.0.105, which crash-looped in the entrypoint)
#
# Usage:
#   scripts/preflight.sh <new-tag> [<reference-tag>] [<expected-addon-version>]
#
#   scripts/preflight.sh v11.0.102-plone6.1
#   scripts/preflight.sh v11.0.102-plone6.1 v11.0.101-plone6.1 7.6
#
# Defaults: reference = the tag named in REF_TAG, expected add-on version is
# only reported (not asserted) unless passed.
set -euo pipefail

REGISTRY="eeacms/eea.docker.plone-climateadapt"
NEW="${1:?usage: preflight.sh <new-tag> [<reference-tag>] [<expected-addon-version>]}"
REF="${2:-${REF_TAG:-}}"
EXPECT_ADDON="${3:-}"

fail() { echo "FAIL: $*" >&2; exit 1; }
note() { echo "  $*"; }

echo "== 1. pull =="
docker pull -q "$REGISTRY:$NEW" >/dev/null || fail "cannot pull $REGISTRY:$NEW - the build has not finished or the tag does not exist"

echo "== 2. what is actually inside =="
addon=$(docker run --rm --entrypoint "" "$REGISTRY:$NEW" sh -lc \
  'ls -d /app/lib/python3.12/site-packages/eea.climateadapt-* | sed "s#.*eea.climateadapt-##;s#-py.*##"' 2>/dev/null)
note "eea.climateadapt: $addon"
if [ -n "$EXPECT_ADDON" ] && [ "$addon" != "$EXPECT_ADDON" ]; then
  fail "add-on is $addon, expected $EXPECT_ADDON - the build reused a cached checkout (see the comment in requirements.txt)"
fi
fetch=$(docker run --rm --entrypoint "" "$REGISTRY:$NEW" sh -lc \
  'grep -c "def fetch_json" /app/lib/python3.12/site-packages/eea/climateadapt/fetch.py 2>/dev/null || echo 0' 2>/dev/null)
note "fetch.py present (fetch_json defs): $fetch"

echo "== 3. dependency drift vs ${REF:-none} =="
docker run --rm --entrypoint "" "$REGISTRY:$NEW" sh -lc '/app/bin/pip freeze 2>/dev/null' | sort > "/tmp/preflight-$NEW.txt"
if [ -n "$REF" ]; then
  docker pull -q "$REGISTRY:$REF" >/dev/null
  docker run --rm --entrypoint "" "$REGISTRY:$REF" sh -lc '/app/bin/pip freeze 2>/dev/null' | sort > "/tmp/preflight-$REF.txt"
  if diff -u "/tmp/preflight-$REF.txt" "/tmp/preflight-$NEW.txt" > "/tmp/preflight-drift.txt"; then
    note "package sets identical"
  else
    echo "  --- changed packages (excluding the git-pinned add-on line) ---"
    grep -E '^[-+]' "/tmp/preflight-drift.txt" | grep -v 'eea.climateadapt @' | grep -vE '^[-+]{3}' | sed 's/^/  /'
    echo
    fail "dependency drift detected. Every line above must be intentional. If a package moved onto a newer major (Plone 6.2/7 packages on a 6.1.6 base is the known failure mode), pin it in constraints.txt and rebuild. Full diff: /tmp/preflight-drift.txt"
  fi
else
  note "no reference tag given - snapshot saved to /tmp/preflight-$NEW.txt"
fi

echo "== 4. does Zope actually start, under production's read-only root? =="
name="preflight-$$"
# --read-only plus writable /tmp and /data mirrors the cca-backend Deployment
# (readOnlyRootFilesystem: true, emptyDir on /data and /tmp). Without it the
# check passes on images that die the moment they reach production: the
# entrypoint's etc/zope.conf.d append writes to /app/etc and fails there.
# --init because without an init the container's PID 1 becomes a zombie on
# removal and `docker rm -f` errors out.
docker run -d --init --name "$name" -p 127.0.0.1:8099:8080 \
  --read-only --tmpfs /tmp --tmpfs /data \
  "$REGISTRY:$NEW" >/dev/null
started=no
for _ in $(seq 1 12); do
  sleep 15
  if docker logs "$name" 2>&1 | grep -q "Serving on http://"; then started=yes; break; fi
  if [ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null)" = "false" ]; then
    echo "  --- container exited ---"
    docker logs "$name" 2>&1 | tail -25 | sed 's/^/  /'
    docker rm -f "$name" >/dev/null
    fail "container exited before serving - this is the v11.0.99 failure mode"
  fi
done
errors=$(docker logs "$name" 2>&1 | grep -icE 'ImportError|ZopeXMLConfigurationError|Traceback' || true)
docker rm -f "$name" >/dev/null
[ "$started" = yes ] || fail "container never reached 'Serving on' within 180s"
note "reached 'Serving on http://0.0.0.0:8080'"
[ "$errors" -eq 0 ] || fail "$errors ImportError/Traceback line(s) in the startup log"

echo
echo "PASS: $REGISTRY:$NEW - add-on $addon, no unexpected drift, Zope starts clean"
echo "next: warm the cluster mirror, bump appVersion in the cca-backend chart, helm diff, then upgrade"
