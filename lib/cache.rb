# BuildCache: content-based fingerprinting and a tiny JSON manifest, used by
# Format/build and docs/build to skip rebuilding versions whose inputs are
# unchanged. Standard library only (digest, json, find, fileutils, pathname).
#
# A fingerprint is a SHA-256 over the sorted set of files reachable from the
# given paths. Each file contributes both its path (relative to a root) and a
# digest of its contents, so edits, renames, moves, and deletions all change
# the fingerprint. Symlinks contribute their target string and are not followed.
require 'digest'
require 'json'
require 'find'
require 'fileutils'
require 'pathname'

module BuildCache
  # Content fingerprint over a set of files/directories. Directories are walked
  # recursively. Missing paths contribute a fixed "absent" marker and never
  # raise. Returns a 64-char hex SHA-256 string.
  def self.fingerprint(paths, root:)
    root_abs = File.expand_path(root)
    entries = []

    Array(paths).each do |p|
      if File.symlink?(p)
        entries << [relpath(p, root_abs), "L\0#{File.readlink(p)}"]
      elsif File.directory?(p)
        Find.find(p) do |fp|
          if File.symlink?(fp)
            entries << [relpath(fp, root_abs), "L\0#{File.readlink(fp)}"]
            Find.prune # never follow symlinks (e.g. figures/diagrams links)
          elsif File.file?(fp)
            entries << [relpath(fp, root_abs), "F\0#{Digest::SHA256.file(fp).hexdigest}"]
          end
        end
      elsif File.file?(p)
        entries << [relpath(p, root_abs), "F\0#{Digest::SHA256.file(p).hexdigest}"]
      else
        entries << [relpath(p, root_abs), 'A'] # absent
      end
    end

    acc = Digest::SHA256.new
    entries.sort_by(&:first).each do |rel, payload|
      acc.update(rel)
      acc.update("\0")
      acc.update(payload)
      acc.update("\0")
    end
    acc.hexdigest
  end

  # Compose several fingerprints into one (e.g. generator ⊕ model).
  def self.combine(*fingerprints)
    acc = Digest::SHA256.new
    fingerprints.each do |f|
      acc.update(f.to_s)
      acc.update("\0")
    end
    acc.hexdigest
  end

  # Parsed JSON manifest (key => fingerprint). Returns {} when the file is
  # absent, empty, or unparseable.
  def self.load_manifest(path)
    return {} unless File.file?(path)
    data = File.read(path)
    return {} if data.strip.empty?
    JSON.parse(data)
  rescue JSON::ParserError, Errno::ENOENT
    {}
  end

  # Write the manifest as pretty JSON, atomically (temp file + rename),
  # creating the parent directory if needed.
  def self.save_manifest(path, manifest)
    FileUtils.mkdir_p(File.dirname(path))
    tmp = "#{path}.tmp.#{Process.pid}"
    File.write(tmp, JSON.pretty_generate(manifest))
    File.rename(tmp, path)
  end

  # True iff the stored fingerprint matches AND the output path still exists.
  def self.fresh?(manifest, key, fingerprint, output_path)
    manifest[key] == fingerprint && File.exist?(output_path)
  end

  # Paths whose content determines a version's built site (deploy/VersionX): the
  # generated markdown in build/VersionX AND the version's figures/diagrams
  # images. The generator links figures/diagrams into build/VersionX as symlinks,
  # which fingerprint() does not follow, so the images must be hashed from their
  # real location (VersionX/figures, VersionX/diagrams) or an image-only change
  # would not invalidate the site.
  def self.version_site_inputs(base, version)
    [File.join(base, 'build', "Version#{version}"),
     File.join(base, "Version#{version}", 'figures'),
     File.join(base, "Version#{version}", 'diagrams')]
  end

  def self.relpath(path, root_abs)
    Pathname.new(File.expand_path(path)).relative_path_from(Pathname.new(root_abs)).to_s
  end
end
