require 'fileutils'

# Build the shell commands that deploy the local deploy/ tree to the remote
# incrementally, over ssh. First a preflight that the remote has rsync, then one
# rsync per entry: directories sync with --delete (so stale files *within that
# entry* are pruned) while files copy plainly. Because each directory entry is
# synced on its own, remote version dirs not in `entries` are left untouched.
def deploy_commands(entries, user, host, remote_dir, deploy_root: 'deploy')
  cmds = ["ssh #{user}@#{host} 'command -v rsync >/dev/null'"]
  entries.each do |e|
    if File.directory?(File.join(deploy_root, e))
      cmds << "rsync -az --delete #{deploy_root}/#{e}/ #{user}@#{host}:#{remote_dir}/#{e}/"
    else
      cmds << "rsync -az #{deploy_root}/#{e} #{user}@#{host}:#{remote_dir}/#{e}"
    end
  end
  cmds
end
