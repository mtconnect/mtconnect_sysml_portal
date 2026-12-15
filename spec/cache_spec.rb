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
      BuildCache.save_manifest("#{d}/sub/m.json", { 'generator:2.9' => 'abc' })
      expect(BuildCache.load_manifest("#{d}/sub/m.json")).to eq({ 'generator:2.9' => 'abc' })
    end
  end

  it 'version_site_inputs makes an image-only change invalidate, despite the build/ figures symlink' do
    Dir.mktmpdir do |base|
      FileUtils.mkdir_p("#{base}/Version9.9/figures")
      FileUtils.mkdir_p("#{base}/Version9.9/diagrams")
      File.write("#{base}/Version9.9/figures/f.png", 'image-v1')
      FileUtils.mkdir_p("#{base}/build/Version9.9")
      File.write("#{base}/build/Version9.9/page.md", '# page')
      # The generator links the version's figures into build/VersionX as a symlink.
      File.symlink("#{base}/Version9.9/figures", "#{base}/build/Version9.9/figures")

      inputs = BuildCache.version_site_inputs(base, '9.9')
      before = BuildCache.fingerprint(inputs, root: base)
      File.write("#{base}/Version9.9/figures/f.png", 'image-v2') # image-only change
      expect(BuildCache.fingerprint(inputs, root: base)).not_to eq(before)
    end
  end

  it 'fresh? requires matching fingerprint AND an existing output path' do
    Dir.mktmpdir do |d|
      m = { 'k' => 'fp' }
      expect(BuildCache.fresh?(m, 'k', 'fp', d)).to be(true)
      expect(BuildCache.fresh?(m, 'k', 'fp', "#{d}/missing")).to be(false)
      expect(BuildCache.fresh?(m, 'k', 'other', d)).to be(false)
    end
  end
end
