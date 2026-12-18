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

# Zope configuration snippets. docker-entrypoint.sh appends every
# etc/zope.conf.d/*.conf to etc/zope.conf once per container lifetime, which is
# how a zope.conf directive gets set without touching the base image. The only
# one right now disables XML-RPC publishing; see
# etc/zope.conf.d/01-disable-xmlrpc.conf for why.
#
# This COPY is deliberately after the pip layer rather than next to the other
# COPY lines. Docker keys the `pip install` layer off everything above it, so
# moving this line up there would re-run pip and re-resolve all 288 packages -
# the failure described under "Build traps" in README.md, which cost a broken
# release (v11.0.99). Keeping it here leaves that layer byte-identical.
COPY --chown=plone:plone ./etc/zope.conf.d/ /app/etc/zope.conf.d/
