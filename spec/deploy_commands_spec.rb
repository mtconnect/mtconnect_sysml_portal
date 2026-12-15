require_relative '../deploy_commands'
require 'tmpdir'
require 'fileutils'

RSpec.describe 'deploy_commands' do
  # A self-contained deploy/ tree so dir-vs-file classification is deterministic
  # and not coupled to leftover build output.
  around do |example|
    Dir.mktmpdir do |d|
      FileUtils.mkdir_p("#{d}/deploy/Version2.9")
      FileUtils.mkdir_p("#{d}/deploy/assets")
      File.write("#{d}/deploy/404.html", 'x')
      Dir.chdir(d) { example.run }
    end
  end

  it 'uses rsync over ssh with --delete for directory entries' do
    cmds = deploy_commands(['assets', 'Version2.9'], 'deploy', 'h', '/opt/redmine/model')
    expect(cmds).to include(
      a_string_matching(%r{\Arsync -az --delete deploy/Version2\.9/ deploy@h:/opt/redmine/model/Version2\.9/\z})
    )
  end

  it 'uses a plain rsync (no --delete) for file entries' do
    cmds = deploy_commands(['404.html'], 'deploy', 'h', '/opt/redmine/model')
    expect(cmds).to include(
      a_string_matching(%r{\Arsync -az deploy/404\.html deploy@h:/opt/redmine/model/404\.html\z})
    )
  end

  it 'includes a remote rsync preflight check as the first command' do
    cmds = deploy_commands(['assets'], 'deploy', 'h', '/opt/redmine/model')
    expect(cmds.first).to match(/ssh deploy@h .*command -v rsync/)
  end
end
