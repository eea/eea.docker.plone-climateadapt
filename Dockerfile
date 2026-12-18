# Digest-pinned: a mutable tag here means the whole stack can shift under a
# rebuild that changed nothing in this repo. The digest is the amd64 manifest
# of 6.1.7-2 as pulled on 2026-12-16; the cluster is amd64-only, so pinning a
# single-arch digest is safe here. Update it deliberately, together with the
# tag, when the base image is upgraded.
#
# 6.1.7-2 matters for more than the Plone patch bump: it carries
# plone-backend#15, which turns off zope.i18n's runtime .mo compilation. On a
# read-only root filesystem Plone could not compile .po -> .mo at runtime, so
# every request logged warnings and burned CPU retrying it (~277 warnings in
# 20 minutes in production). Compiling at build time is the proper fix; this
# stops the bleeding.
#
# If you move the base, re-read constraints.txt: it pins the Plone packages to
# whatever the base ships, and those numbers change with it.
FROM eeacms/plone-backend:6.1.7-2@sha256:a8834ea649a475634dffc1b28667d4d32c1ee37c280261de857156eca51d59c3

RUN runDeps="vim tmux mc" \
  && apt-get update \
  && apt-get install -y --no-install-recommends $runDeps \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

COPY requirements.txt constraints.txt /app/
COPY ./etc/zodbpack.conf /app/etc/zodbpack.conf

RUN ./bin/pip install -r requirements.txt -c constraints.txt ${PIP_PARAMS} \
  && find /app -not -user plone -exec chown plone:plone {} \+

# Zope configuration snippets, applied at BUILD time.
#
# The base image offers etc/zope.conf.d/*.conf, which docker-entrypoint.sh
# appends to the selected instance conf when the container starts. That does not
# work here. The append writes into /app/etc/, and production runs with
# readOnlyRootFilesystem=true and only /data and /tmp writable, so the write
# fails and the container exits 1 before Zope ever starts:
#
#   /app/docker-entrypoint.sh: line 127: etc/zope.conf: Read-only file system
#
# That path had never run in this image before, because the base image ships
# etc/zope.conf.d/ with only .gitkeep, so the loop always skipped. Shipping a
# snippet in v11.0.105-plone6.1 was the first time it executed, and it crash-
# looped production. See the notes on that release.
#
# So the snippets are folded into the instance confs while building, and the
# snippet directory is emptied so the runtime path can never fire again.
#
# Only files declaring `instancehome` are real Zope instance confs. The other
# two - etc/relstorage_pack.conf and etc/zodbpack.conf - are <relstorage>
# fragments included by one of them, and a top-level directive in those would
# break the pack cron.
#
# This stays after the pip layer rather than next to the other COPY lines:
# Docker keys the `pip install` layer off everything above it, so moving it up
# would re-run pip and re-resolve all 288 packages - the failure described under
# "Build traps" in README.md, which cost a broken release (v11.0.99).
COPY ./etc/zope.conf.d/ /tmp/zope-conf-snippets/
RUN set -eux; \
    for snip in /tmp/zope-conf-snippets/*.conf; do \
      test -e "$snip" || continue; \
      for conf in /app/etc/*.conf; do \
        grep -q '^instancehome ' "$conf" || continue; \
        printf '\n# --- build-time snippet: %s ---\n' "$(basename "$snip")" >> "$conf"; \
        cat "$snip" >> "$conf"; \
      done; \
    done; \
    rm -rf /tmp/zope-conf-snippets /app/etc/zope.conf.d/*.conf
