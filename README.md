# eea.docker.plone-climateadapt

Docker image for the Climate-ADAPT Plone backend (`eeacms/eea.docker.plone-climateadapt`).
Base image: `eeacms/plone-backend:6.1.7-2`, digest-pinned in `Dockerfile`.

The Plone add-on and the other git dependencies are installed from
`requirements.txt`; runtime constraints live in `constraints.txt`.

## Which branch of the add-on ships

**`staging`.** `requirements.txt` installs
`eea.climateadapt @ git+…@<commit>`, and that commit is a commit on the add-on's
`staging` branch — not `develop`, not `master`. A fix merged to `develop` or
`master` is **not** in production until it reaches `staging`.

## Release procedure

1. Get the change onto the add-on's `staging` branch (PR; if it conflicts,
   cherry-pick onto `staging` rather than merging a whole branch through).
2. Point `requirements.txt` at the new commit sha:

   ```
   eea.climateadapt @ git+https://github.com/eea/eea.climateadapt.plone.git@<full-sha>
   ```

   Keep the human-readable ref in the comment above it. **Never pin a branch
   name** — see *Build traps* below.
3. Commit to `staging` and push.
4. Cut a GitHub release tagged `v11.0.<N>-plone6.1` **targeting `staging`**:

   ```
   gh release create v11.0.102-plone6.1 --target staging --title v11.0.102-plone6.1 --notes "..."
   ```

   There is no CI in this repository. The Docker Hub image is built by Docker
   Hub's GitHub integration when the tag appears; expect ~12–15 minutes.
5. **Run the pre-flight check before deploying anything:**

   ```
   scripts/preflight.sh v11.0.102-plone6.1 v11.0.101-plone6.1 7.6
   ```

   It pulls the image, asserts the add-on version, diffs the full package set
   against the previous release, and boots the container to confirm Zope
   reaches `Serving on` without import errors.
6. Confirm the cluster image mirror can serve the tag (a throwaway pod with
   `--command -- true` is enough), then bump `appVersion` in the `cca-backend`
   chart, release the chart, `helm diff`, `helm upgrade`.

## Zope configuration snippets

`etc/zope.conf.d/*.conf` are folded into `etc/<conf>.conf` **at image build
time**, by the `RUN` block in the Dockerfile. Only confs that declare
`instancehome` are patched — `relstorage_pack.conf` and `zodbpack.conf` are
`<relstorage>` fragments included by one of them, and a top-level directive in
those would break the pack cron.

They are **not** applied at container start, even though the base image supports
that. Its `docker-entrypoint.sh` appends the snippets to `/app/etc/zope.conf`,
and production runs `readOnlyRootFilesystem: true` with only `/data` and `/tmp`
writable — the append fails and the container exits 1 before Zope starts. That
is what broke `v11.0.105-plone6.1`; see Retired tags below.

Currently shipped:

| file | effect |
|---|---|
| `01-disable-xmlrpc.conf` | `enable-xmlrpc off` — Zope refuses XML-RPC publishing |

XML-RPC is unused here (Volto, the translation services and the cron jobs all go
through the JSON REST API) and it is a second publishing path into every Zope
object, so it is switched off rather than filtered at the edge. The 2026-12-15
Plone hotfix reviews in taskman #311988 / #311987 recommended this explicitly;
the ingress rules they added check the declared `Content-Type`, which is a
filter, not a switch. Verified against a container run with `--read-only`, the
way production runs it:

```
without the directive:  POST /  Content-Type: text/xml  ->  404 NotFound    (published, traversal fails)
with the directive:     POST /  Content-Type: text/xml  ->  400 BadRequest  (request type refused)
GET /                                             ->  200 in both cases
GET /ok, GET /++api++                             ->  200 in both cases
```

The snippet `COPY` and the `RUN` that applies it sit **after** the `pip install`
layer in the Dockerfile, on purpose — see build trap 2 below.

## Build traps (both hit in production on 2026-12-09)

**1. A new tag can contain old code.** Docker keys the `RUN ./bin/pip install`
layer off the content of `requirements.txt`. If a dependency is pinned to a
*branch*, moving that branch does not change the file, the layer is reused, and
the build ships the previous checkout under a new version number. `v11.0.97` and
`v11.0.98` were both cut this way and both contained `eea.climateadapt
7.5.dev0`. Both tags were deleted.

**2. Busting that cache re-resolves everything.** When the pip layer really
runs, pip resolves all 288 packages against whatever PyPI and the EEA egg repo
offer that day. The first honest build in months moved `plone.app.layout`
5.0.3 → 7.0.0a7, `plone.base` 3.1.2 → 4.0.2, `plone.formwidget.geolocation`
3.0.7 → 4.0.1 and `Products.CMFPlone` 6.1.6 → 6.2.3 — Plone 6.2/7 packages on a
6.1.6 base. Zope died loading `plone/app/layout/users/configure.zcml`
(`ImportError: cannot import name 'generate_login_name' from
'plone.app.users.utils'`) and every pod crash-looped. Production was rolled
back; `v11.0.99` is marked *BROKEN — DO NOT DEPLOY*.

`constraints.txt` holds the packages that drifted at their base-image versions.
If a future build drifts something else, add it there rather than shipping it.

**3. Moving the base image means re-reading `constraints.txt`.** Those pins are
the base's own versions, so they go stale in both directions. `6.1.6-1 → 6.1.7-2`
ships `Products.CMFPlone 6.1.6 → 6.1.7` and `plone.base 3.1.2 → 3.1.3`; leaving
the old pins would have pip *downgrade* packages the base already installed, i.e.
build a half-6.1.6/half-6.1.7 stack. Check with:

```
docker run --rm --entrypoint sh eeacms/plone-backend:<new> -c '/app/bin/pip freeze' \
  | grep -E '^(Products.CMFPlone|plone.base|plone.app.layout|Zope)='
```

## Retired tags

`v11.0.97-plone6.1`, `v11.0.98-plone6.1` (old add-on code, tags deleted) and
`v11.0.99-plone6.1` (dependency drift, crashes at startup — release notes say
so) must not be deployed.

`v11.0.105-plone6.1` must not be deployed either. It shipped `enable-xmlrpc off`
as an `etc/zope.conf.d/` snippet applied at container start, which means writing
to `/app/etc/zope.conf` — impossible under production's `readOnlyRootFilesystem:
true`. The container exits 1 before Zope starts:

```
/app/docker-entrypoint.sh: line 127: etc/zope.conf: Read-only file system
```

The base image ships no snippets, so that entrypoint path had never executed in
this image before. Attempted in production via `cca-backend 0.25.0` on
2026-12-18; the new pods crash-looped and `--atomic` rolled the release back to
0.24.3 / `v11.0.104-plone6.1`. Fixed by applying snippets at build time, and
`scripts/preflight.sh` now boots the candidate with `--read-only` so this class
of failure cannot pass pre-flight again.
