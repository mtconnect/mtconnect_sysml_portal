# Incremental Build & Deploy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the SysML portal build rebuild only the versions whose model, generator, or Jekyll theme changed — locally and in CI — and deploy only changed files.

**Architecture:** A shared `lib/cache.rb` content-hashes each stage's inputs into a fingerprint stored in a per-stage JSON manifest colocated with that stage's output dir. `Format/build` and `docs/build` skip any version whose fingerprint matches and whose output exists. CI persists `build/`/`deploy/` across runs with `actions/cache`; `deploy_pages` switches to rsync-over-ssh.

**Tech Stack:** Ruby (stdlib `digest`/`json`/`find`), RSpec (via the existing `Format/Gemfile` bundle), GitHub Actions, rsync/ssh.

**Spec:** `superpowers/specs/2026-12-15-incremental-build-deploy-design.md`

## Global Constraints

- `lib/cache.rb` uses only the Ruby standard library (`digest`, `json`, `find`, `fileutils`) — no new gems.
- Change detection is **content hash (SHA‑256)**, never mtime, for correctness across git checkouts / CI runners.
- Fingerprints incorporate each input file's **path relative to a given root** as well as its contents, so renames/moves/deletes change the fingerprint.
- Manifests live inside their stage's output dir: `build/.build-cache.json` (generator), `deploy/.build-cache.json` (Jekyll). Both are already covered by the `build/` and `deploy/` gitignore entries.
- Escape hatch: a non-empty `FORCE_REBUILD` env var bypasses the cache in both stages.
- Preserve existing behavior exactly when nothing is cached (first run) and under `FORCE_REBUILD` — output must be byte-identical to today's full build.
- Deploy must preserve selective semantics: only entries listed from `build.yml` are replaced on the remote; other remote version dirs are left untouched.

## Review Focus

- **Stale output dir, matching fingerprint** (output dir deleted by hand but manifest still lists it) → must rebuild, not skip. Covered by Task 1 `fresh?` requiring the output path to exist.
- **Theme-only edit** (no model/generator change) → Jekyll must re-run for all versions. Covered by Task 3's theme-fingerprint test.
- **Renamed/removed generator source file** (same total bytes) → fingerprint must change. Covered by Task 1's path-sensitivity test.
- **Missing input path** (e.g. a version with no `figures/` yet) → fingerprint computes without raising. Covered by Task 1's missing-path test.
- **Corrupt/old-format manifest JSON** → treated as empty (full rebuild), never a crash. Covered by Task 1's bad-manifest test.

---

### Task 1: `lib/cache.rb` — fingerprint + manifest module

**Files:**
- Create: `lib/cache.rb`
- Create: `spec/cache_spec.rb`
- Test: `spec/cache_spec.rb`

**Interfaces:**
- Consumes: nothing (stdlib only).
- Produces (module `BuildCache`, all module functions):
  - `fingerprint(paths, root:) -> String` — 64‑char hex SHA‑256 over the sorted
    set of files reachable from `paths` (directories walked recursively). Each
    file contributes its path relative to `root` plus its contents. A path that
    does not exist contributes a fixed "absent" marker for that relative name and
    does not raise. Symlinks contribute their target path string, not followed.
  - `combine(*fingerprints) -> String` — hex SHA‑256 over the concatenation of
    the given fingerprint strings (for composing stage inputs, e.g. generator ⊕
    model).
  - `load_manifest(path) -> Hash` — parsed JSON `{key => fingerprint}`; returns
    `{}` if the file is absent, empty, or unparseable.
  - `save_manifest(path, manifest)` — writes pretty JSON atomically
    (write temp + rename), creating the parent dir if needed.
  - `fresh?(manifest, key, fingerprint, output_path) -> Boolean` — true iff
    `manifest[key] == fingerprint` **and** `File.exist?(output_path)`.

- [ ] **Step 1: Write the failing tests** in `spec/cache_spec.rb`

```ruby
require_relative '../lib/cache'
require 'tmpdir'
require 'fileutils'

RSpec.describe BuildCache do
  it 'is stable for identical content and changes when a file changes' do
    Dir.mktmpdir do |d|
      File.write("#{d}/a.txt", 'hello')
      f1 = BuildCache.fingerprint([d], root: d)
      f2 = BuildCache.fingerprint([d], root: d)
      expect(f1).to eq(f2)
      File.write("#{d}/a.txt", 'world')
      expect(BuildCache.fingerprint([d], root: d)).not_to eq(f1)
    end
  end

  it 'changes when a file is renamed even if total bytes are unchanged' do
    Dir.mktmpdir do |d|
      File.write("#{d}/a.txt", 'x'); f1 = BuildCache.fingerprint([d], root: d)
      FileUtils.mv("#{d}/a.txt", "#{d}/b.txt")
      expect(BuildCache.fingerprint([d], root: d)).not_to eq(f1)
    end
  end

  it 'does not raise on a missing path' do
    Dir.mktmpdir do |d|
      expect { BuildCache.fingerprint(["#{d}/nope", d], root: d) }.not_to raise_error
    end
  end

  it 'treats a corrupt manifest as empty' do
    Dir.mktmpdir do |d|
      File.write("#{d}/m.json", '{not json')
      expect(BuildCache.load_manifest("#{d}/m.json")).to eq({})
    end
  end

  it 'round-trips a manifest' do
    Dir.mktmpdir do |d|
      BuildCache.save_manifest("#{d}/sub/m.json", {'generator:2.9' => 'abc'})
      expect(BuildCache.load_manifest("#{d}/sub/m.json")).to eq({'generator:2.9' => 'abc'})
    end
  end

  it 'fresh? requires matching fingerprint AND an existing output path' do
    Dir.mktmpdir do |d|
      m = {'k' => 'fp'}
      expect(BuildCache.fresh?(m, 'k', 'fp', d)).to be(true)
      expect(BuildCache.fresh?(m, 'k', 'fp', "#{d}/missing")).to be(false)
      expect(BuildCache.fresh?(m, 'k', 'other', d)).to be(false)
    end
  end
end
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `BUNDLE_GEMFILE=Format/Gemfile bundle exec rspec spec/cache_spec.rb`
Expected: FAIL (`uninitialized constant BuildCache`).

- [ ] **Step 3: Implement `BuildCache` in `lib/cache.rb`**

Module functions per the Interfaces block. `fingerprint` walks each path with
`Find.find` (skipping nothing), builds a sorted list of
`[relative_path, content_or_marker]`, and feeds each pair into one
`Digest::SHA256` accumulator with a separator so field boundaries are
unambiguous. Use `File.lstat` to detect symlinks and hash `File.readlink`
instead of contents. `load_manifest` rescues `JSON::ParserError`/`Errno::ENOENT`
to `{}`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `BUNDLE_GEMFILE=Format/Gemfile bundle exec rspec spec/cache_spec.rb`
Expected: PASS (6 examples).

- [ ] **Step 5: Commit**

```bash
git add lib/cache.rb spec/cache_spec.rb
git commit -m "Add BuildCache content-fingerprint and manifest module"
```

---

### Task 2: Incremental generator stage — `Format/build`

**Files:**
- Modify: `Format/build`
- Test: manual verification run (the generator needs the full model; no unit test)

**Interfaces:**
- Consumes: `BuildCache.fingerprint`, `combine`, `load_manifest`, `save_manifest`, `fresh?` (Task 1).
- Produces: `build/Version{v}` dirs + `build/.build-cache.json` with keys `generator:{v}`.

- [ ] **Step 1: Implement the per-version cache gate**

In `Format/build`, after computing `base` and `versions`:
- `require '../lib/cache'`.
- Compute the generator fingerprint once:
  `gen_fp = BuildCache.fingerprint(['src', 'Gemfile'], root: File.dirname(__FILE__))`.
- `manifest_path = File.join(base, 'build', '.build-cache.json')`;
  `manifest = BuildCache.load_manifest(manifest_path)`; `FileUtils.mkdir_p(File.join(base, 'build'))`.
- `force = !ENV['FORCE_REBUILD'].to_s.empty?`.
- For each `version`:
  - `model_fp = BuildCache.fingerprint([File.join(base, "Version#{version}")], root: base)`.
  - `fp = BuildCache.combine(gen_fp, model_fp)`.
  - `dir = File.join(base, 'build', "Version#{version}")`.
  - If `!force && BuildCache.fresh?(manifest, "generator:#{version}", fp, dir)`:
    print `"Version #{version}: up to date (cached)"` and `next`.
  - Else: `FileUtils.rm_r(dir) if File.exist?(dir)`; `FileUtils.mkdir_p(dir)`;
    `system("ruby src/generate.rb -v #{version} ghpages") || raise("generate failed for #{version}")`;
    `manifest["generator:#{version}"] = fp`.
- After the loop: `BuildCache.save_manifest(manifest_path, manifest)`.

- [ ] **Step 2: Verify a cold build still works (one version)**

Run: `cd Format && rm -rf ../build/Version2.9 && FORCE_REBUILD= ./build 2.9`
Expected: builds `build/Version2.9`, writes `build/.build-cache.json`.

- [ ] **Step 3: Verify the second run skips**

Run: `cd Format && ./build 2.9`
Expected: prints `Version 2.9: up to date (cached)`, finishes in ~seconds, does
not re-run the generator.

- [ ] **Step 4: Verify FORCE_REBUILD overrides**

Run: `cd Format && FORCE_REBUILD=1 ./build 2.9`
Expected: rebuilds despite the matching fingerprint.

- [ ] **Step 5: Commit**

```bash
git add Format/build
git commit -m "Make Format/build incremental per version via BuildCache"
```

---

### Task 3: Incremental Jekyll stage — `docs/build`

**Files:**
- Modify: `docs/build`
- Test: manual verification run (Jekyll needs the stage-1 output; no unit test)

**Interfaces:**
- Consumes: `BuildCache` (Task 1); `build/Version{v}` output (Task 2).
- Produces: `deploy/Version{v}` dirs + `deploy/.build-cache.json` with keys `jekyll:{v}`.

- [ ] **Step 1: Add a cache gate around the per-version `build_version` call**

In `docs/build`:
- `require '../lib/cache'`.
- Compute the theme fingerprint once over the theme inputs copied into every
  Jekyll source, rooted at the docs dir:
  `theme_fp = BuildCache.fingerprint(%w[_config.yml _includes _layouts _sass 404.html assets home.md Gemfile build], root: File.dirname(__FILE__))`.
- `manifest_path = File.join(base, 'deploy', '.build-cache.json')`;
  `FileUtils.mkdir_p(File.join(base, 'deploy'))`;
  `manifest = BuildCache.load_manifest(manifest_path)`;
  `force = !ENV['FORCE_REBUILD'].to_s.empty?`.
- Keep `write_root_page(...)` and `build_version(base, 'Root', '')` running every time.
- In the `versions.each` loop, before calling `build_version(base, "Source#{version}", "Version#{version}", version)`:
  - `build_out = File.join(base, 'build', "Version#{version}")`.
  - `fp = BuildCache.combine(theme_fp, BuildCache.fingerprint([build_out], root: base))`.
  - `deploy_dir = File.join(base, 'deploy', "Version#{version}")`.
  - If `!force && BuildCache.fresh?(manifest, "jekyll:#{version}", fp, deploy_dir)`:
    print `"Version #{version}: Jekyll output up to date (cached)"` and `next`.
  - Else call `build_version(...)` and set `manifest["jekyll:#{version}"] = fp`.
- After the loop (before the search-index copy): `BuildCache.save_manifest(manifest_path, manifest)`.
- Leave the final "Replacing top level search index" copy as-is — but guard it so
  it only runs when `deploy/Version#{latest}/assets/js/search-data.json` exists
  (it always will after a cached or fresh build).

- [ ] **Step 2: Verify a cold Jekyll build (one version)**

Run (requires `build/Version2.9` from Task 2): `cd docs && rm -rf ../deploy/Version2.9 && ./build 2.9`
Expected: builds `deploy/Version2.9`, writes `deploy/.build-cache.json`.

- [ ] **Step 3: Verify the second run skips Jekyll for that version**

Run: `cd docs && ./build 2.9`
Expected: prints `Version 2.9: Jekyll output up to date (cached)`; the root page
still rebuilds; no `jekyll build` for 2.9.

- [ ] **Step 4: Verify a theme edit invalidates**

Run: `touch docs/home.md && cd docs && ./build 2.9`
Expected: re-runs `jekyll build` for 2.9 (theme fingerprint changed).
Then restore: `git checkout -- docs/home.md`.

- [ ] **Step 5: Commit**

```bash
git add docs/build
git commit -m "Make docs/build (Jekyll) incremental per version via BuildCache"
```

---

### Task 4: `clean` escape-hatch script

**Files:**
- Create: `clean`
- Modify: `README.md` (document `FORCE_REBUILD` and `./clean`)

**Interfaces:**
- Consumes: nothing.
- Produces: a `clean` executable that fully resets the cache.

- [ ] **Step 1: Write `clean`**

A `#!/bin/sh` script that removes `build`, `deploy`, `docs/tmp`, and is safe to
run from the repo root:
```sh
#!/bin/sh
set -e
rm -rf build deploy docs/tmp
echo "Cleaned build/, deploy/, docs/tmp/ (next generate will be a full rebuild)."
```
`chmod +x clean`.

- [ ] **Step 2: Document in README.md**

Add a short "Incremental builds" subsection: `generate` only rebuilds changed
versions; a version rebuilds when its model (`Version{v}/`) or the generator
(`Format/src`) changes (stage 1) or when the markdown or Jekyll theme changes
(stage 2); set `FORCE_REBUILD=1` to force a full rebuild; run `./clean` to drop
all cached output.

- [ ] **Step 3: Verify**

Run: `./clean && ls build deploy 2>&1 | head`
Expected: both dirs gone; message printed.

- [ ] **Step 4: Commit**

```bash
git add clean README.md
git commit -m "Add clean script and document incremental build cache"
```

---

### Task 5: Incremental deploy — `deploy_pages`

**Files:**
- Modify: `deploy_pages`
- Create: `spec/deploy_commands_spec.rb`
- Test: `spec/deploy_commands_spec.rb`

**Interfaces:**
- Consumes: `build.yml` (`build`, `production`, `development`).
- Produces: a testable `deploy_commands(entries, user, host, remote_dir)` helper +
  rsync-over-ssh execution.

- [ ] **Step 1: Write the failing test** in `spec/deploy_commands_spec.rb`

```ruby
require_relative '../deploy_commands'

RSpec.describe 'deploy_commands' do
  let(:cmds) { deploy_commands(['assets', 'Version2.9'], 'deploy', 'h', '/opt/redmine/model') }

  it 'uses rsync over ssh with --delete for directory entries' do
    expect(cmds).to include(
      a_string_matching(%r{\Arsync -az --delete deploy/Version2\.9/ deploy@h:/opt/redmine/model/Version2\.9/\z})
    )
  end

  it 'includes a remote rsync preflight check' do
    expect(cmds.first).to match(/ssh deploy@h .*command -v rsync/)
  end
end
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `BUNDLE_GEMFILE=Format/Gemfile bundle exec rspec spec/deploy_commands_spec.rb`
Expected: FAIL (`cannot load such file -- ./deploy_commands`).

- [ ] **Step 3: Implement `deploy_commands` in `deploy_commands.rb`**

`deploy_commands(entries, user, host, remote_dir) -> Array<String>`:
- First element: a preflight `ssh #{user}@#{host} 'command -v rsync >/dev/null'`.
- For each entry, if it is a directory under `deploy/`
  (`File.directory?("deploy/#{entry}")`): an `rsync -az --delete deploy/#{entry}/ #{user}@#{host}:#{remote_dir}/#{entry}/`;
  otherwise a file rsync `rsync -az deploy/#{entry} #{user}@#{host}:#{remote_dir}/#{entry}`.
- (Pure string construction; the directory check reads the local `deploy/` tree.)

- [ ] **Step 4: Rewrite `deploy_pages` to use it**

`deploy_pages` requires `./deploy_commands`, builds the entry list exactly as
today (`['404.html','index.html','assets','figures','robots.txt','sitemap.xml'] + config['build'].map{|v| "Version#{v}"}`),
runs each command from `deploy_commands(...)` with `system(cmd) || raise(cmd)`,
then runs the unchanged `latest`/`development` symlink ssh command. Remove the
tar/scp/`rm -rf`/extract block and the `deploy.tgz` cleanup.

- [ ] **Step 5: Run the test to verify it passes**

Run: `BUNDLE_GEMFILE=Format/Gemfile bundle exec rspec spec/deploy_commands_spec.rb`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add deploy_pages deploy_commands.rb spec/deploy_commands_spec.rb
git commit -m "Deploy incrementally via rsync over ssh"
```

---

### Task 6: CI caching — `.github/workflows/deploy.yml`

**Files:**
- Modify: `.github/workflows/deploy.yml`
- Test: workflow runs in CI (verified on a test push / branch); locally, YAML must parse

**Interfaces:**
- Consumes: the incremental `Format/build` (Task 2) and `docs/build` (Task 3).
- Produces: `build/` and `deploy/` persisted across workflow runs.

- [ ] **Step 1: Cache `build/` in the `build-model` job**

Add, before the "Build model documentation" step, an `actions/cache@v4` step:
- `path: build`
- `key: model-${{ github.run_id }}`
- `restore-keys: |` with `model-` on the next line.
  (`actions/cache` `path` is relative to the repo root / `$GITHUB_WORKSPACE`,
  unaffected by the job's `defaults.run.working-directory: ./Format` — which only
  governs `run:` steps — so `path: build` is correct as written. `Format/build`
  writes to `../build` = repo-root `build/`, matching this path.)

- [ ] **Step 2: Cache `deploy/` in the `build-site` job**

Add, after downloading the `model-docs` artifact and before "Build with Jekyll",
an `actions/cache@v4` step:
- `path: deploy`
- `key: site-${{ github.run_id }}`
- `restore-keys: |` with `site-`.
  (As above, `path: deploy` is repo-root-relative and correct; `docs/build`
  writes to `../deploy` = repo-root `deploy/`.)

- [ ] **Step 3: Verify the workflow parses**

Run: `ruby -ryaml -e "YAML.load_file('.github/workflows/deploy.yml'); puts 'ok'"`
Expected: `ok`.

- [ ] **Step 4: Commit**

```bash
git add .github/workflows/deploy.yml
git commit -m "Persist build/ and deploy/ across CI runs with actions/cache"
```

**Manual CI verification (after merge/push):** trigger the workflow twice with no
model change; confirm the second run restores caches and the build logs show
every version reported as cached. This can only be verified in GitHub Actions.
