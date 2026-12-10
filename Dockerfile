# Digest-pinned: a mutable tag here means the whole stack can shift under a
# rebuild that changed nothing in this repo. The digest is the amd64 manifest
# of 6.1.6-1 as pulled on 2026-12-09; the cluster is amd64-only, so pinning a
# single-arch digest is safe here. Update it deliberately, together with the
# tag, when the base image is upgraded.
FROM eeacms/plone-backend:6.1.6-1@sha256:ad2f560fc36ba2dd479ba009a704300d0b7cb441d74226abc368a66d9b8780ae

RUN runDeps="vim tmux mc" \
  && apt-get update \
  && apt-get install -y --no-install-recommends $runDeps \
  && apt-get clean \
  && rm -rf /var/lib/apt/lists/*

COPY requirements.txt constraints.txt /app/
COPY ./etc/zodbpack.conf /app/etc/zodbpack.conf

RUN ./bin/pip install -r requirements.txt -c constraints.txt ${PIP_PARAMS} \
  && find /app -not -user plone -exec chown plone:plone {} \+
