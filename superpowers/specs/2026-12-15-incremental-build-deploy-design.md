# Incremental Build & Deploy — Design

**Date:** 2026-12-15
**Repo:** `mtconnect_sysml_portal`
**Status:** approved

## Intent & why

The site build rebuilds **all ~10 versions** on every run, through both stages,
even when only one version's model changed. Locally this is a slow iteration
loop; in CI `build/` and `deploy/` start empty every push, so every deploy is a
full rebuild ("slow to update"). Make the build **incremental**: rebuild a
version only when its inputs changed; otherwise reuse cached output. Applies to
local `generate` runs **and** CI.

## How the build works today

`generate` runs two stages, each looping over every version from `build.yml`:

1. **Generator (`Format/build`)** → for each version `v`:
   `rm -rf build/Version{v}` then `ruby src/generate.rb -v {v} ghpages`,
   producing markdown in `build/Version{v}`.
2. **Jekyll (`docs/build`)** → for each version `v`: copy the stage‑1 markdown +
   the Jekyll theme into `docs/tmp/Source{v}`, run `jekyll build` into
   `deploy/Version{v}`. Also builds the root index page into `deploy/`.

Deploy (`deploy_pages`): tar all of `deploy/`, scp ~443 MB to
`projects.mtconnect.org`, `rm -rf` the remote version dirs, extract, recreate
`latest`/`development` symlinks.

`build/` and `deploy/` are gitignored.

## Invalidation inputs (content-hashed)

A version's cache entry is invalid when any of its inputs changed. Change
detection is by **content hash (SHA‑256)**, so it is correct even when mtimes
reset across git checkouts / CI runners.

- **Generator stage, output `build/Version{v}`** — inputs:
  - the version's model dir `Version{v}/` (the `MTConnectSysMLModel.xml`,
    `figures/`, `diagrams/`), and
  - the generator source: `Format/src/**`, `Format/Gemfile`.
  - ⇒ a model edit rebuilds one version; a generator edit rebuilds all.
- **Jekyll stage, output `deploy/Version{v}`** — inputs:
  - the stage‑1 output `build/Version{v}/**`, and
  - the Jekyll theme: `docs/_config.yml`, `_includes/`, `_layouts/`, `_sass/`,
    `assets/`, `404.html`, `home.md`, `docs/Gemfile`, `docs/build`.
  - ⇒ a theme edit re-runs Jekyll for all versions; no change ⇒ nothing rebuilt.

Including the Jekyll theme is a correctness requirement: without it, a
theme-only edit would never redeploy.

## Mechanism

- A shared `lib/cache.rb` (stdlib only: `digest`, `json`, `find`) providing a
  content fingerprint over a set of paths and a JSON manifest of
  `key → fingerprint`.
- Each stage keeps its manifest **inside its own output dir** so it travels with
  that dir's CI cache and artifact:
  - `build/.build-cache.json` (generator keys), written by `Format/build`.
  - `deploy/.build-cache.json` (Jekyll keys), written by `docs/build`.
- Each stage gates per version: if the stored fingerprint matches **and** the
  output dir exists, skip; else rebuild and update the manifest. The
  per-version `rm -rf` happens only for versions actually rebuilt.
- The root index page + top-level search-index copy in `docs/build` still run
  every time (cheap).
- Escape hatch: environment variable `FORCE_REBUILD` (any non-empty value)
  ignores the cache and rebuilds everything; a `clean` script removes
  `build/`, `deploy/`, and both manifests.

## CI

The content-hash manifest is the correctness authority. `actions/cache` is only
persistent storage for the output dirs across runs:

- `build-model` job: cache `build/` keyed `model-${{ github.run_id }}` with
  `restore-keys: model-` (always saves a fresh entry, always restores the
  latest). `Format/build` then rebuilds only changed versions.
- `build-site` job: downloads the `build/` artifact (existing hand-off), caches
  `deploy/` keyed `site-${{ github.run_id }}` with `restore-keys: site-`.
  `docs/build` re-runs Jekyll only for changed versions.

A coarse CI key is fine: `restore-keys` always restores the most recent cache,
and the Ruby fingerprint (which includes figures/diagrams and the theme) decides
what is actually stale.

## Incremental deploy

Replace tar+scp+`rm -rf`+extract with **rsync over ssh**, reusing the existing
ssh key/known_hosts setup. To preserve today's selective semantics (only the
versions listed in `build.yml` are replaced; other remote versions untouched),
rsync **per listed entry** with per-entry `--delete`:

```
for each entry in [404.html, index.html, assets, figures, robots.txt,
                   sitemap.xml, Version{v}...]:
  rsync -az --delete deploy/<entry>/ deploy@host:/opt/redmine/model/<entry>/   # dirs
  rsync -az          deploy/<entry>   deploy@host:/opt/redmine/model/<entry>   # files
```

Then recreate `latest`/`development` symlinks (unchanged). Only changed files
transfer. A preflight `ssh host 'command -v rsync'` check fails loudly if the
remote lacks rsync.

## Approaches considered

- (a) Fingerprint-and-skip in the Ruby scripts — benefits local, and CI once
  outputs are cached.
- (b) CI-only `actions/cache` — no local benefit.
- (c) Both + incremental deploy. **Chosen**, per the request for local + CI and
  "incremental build and deploy": (a) as the shared core, plus `actions/cache`
  to persist outputs across CI runs, plus rsync deploy.

## Non-goals

- No change to generator output content, Jekyll config, or what gets deployed —
  only *when* work happens.
- The `owl` / `json_schema` / `sysml2` generators are not part of `generate`;
  untouched.
- No change to version selection semantics in `build.yml`.
