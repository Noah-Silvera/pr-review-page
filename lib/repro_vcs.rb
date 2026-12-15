require 'open3'
require 'digest'
require 'fileutils'
require 'securerandom'
require 'tmpdir'
require_relative 'commands'
require_relative 'repo_config'

module GenerateReviewArtifact
  module ReproVcs
    Refused = Commands::Refused

    module_function

    def review_checkout(state)
      dir = state.checkout_dir || raise(Refused, "no checkout for #{state.key}: run review-page checkout up #{state.key} first")
      raise Refused, "the checkout for #{state.key} at #{dir} is gone: run review-page checkout up #{state.key}" unless File.directory?(dir)
      raise Refused, "the checkout for #{state.key} has files only: run review-page checkout up #{state.key}" if state.checkout_files_only?

      dir
    end

    def locate(repo, start:, state_checkout: nil)
      root = RepoConfig.root_of(state_checkout) if state_checkout
      mismatch = root && RepoConfig.origin_mismatch(root, repo)
      raise Refused, "#{root}: #{mismatch}, not #{repo}" if mismatch

      root ||= start_root(repo, start) || configured_root(repo, start)
      File.exist?(File.join(root, '.git')) ? Git.new(root) : Jj.new(root)
    end

    def start_root(repo, start)
      root = RepoConfig.root_of(start)
      root if root && !RepoConfig.origin_mismatch(root, repo)
    end

    def configured_root(repo, start)
      dir = RepoConfig.new(repo, checkout: start).value('local_dir')
      return refuse_start(repo, start) if dir.nil?

      root = RepoConfig.root_of(dir)
      raise Refused, "local_dir #{dir} is not a git or jj checkout" unless root && File.directory?(dir)

      mismatch = RepoConfig.origin_mismatch(root, repo)
      raise Refused, "local_dir #{dir}: #{mismatch}, not #{repo}; if another remote names #{repo}: config set --repo #{repo} remote <name>" if mismatch

      root
    end

    def refuse_start(repo, start)
      root = RepoConfig.root_of(start)
      what = root ? "#{root}: #{RepoConfig.origin_mismatch(root, repo)}, not #{repo}" : "no git or jj checkout found from #{start}"
      raise Refused, "#{what}; set local_dir: config set --repo #{repo} local_dir <path>"
    end

    def capture(*argv, chdir: nil)
      out, err, status = Open3.capture3(*argv, **(chdir ? { chdir: } : {}))
      [out, err, status]
    rescue Errno::ENOENT
      raise Refused, "#{argv.first} is not installed"
    end

    class Git
      attr_reader :root

      def initialize(root) = @root = root

      def head_rev = 'HEAD'

      def resolve(rev)
        out, _err, status = ReproVcs.capture('git', '-C', root, 'rev-parse', '--verify', '--quiet', "#{rev}^{commit}")
        status.success? && out.strip.match?(/\A\h{40}\z/) ? out.strip : raise(Refused, "#{rev.inspect} does not resolve to a commit in #{root}")
      end

      def parents(sha) = lines('rev-list', '--parents', '-n', '1', sha).first.to_s.split.drop(1)

      def merge_base(first, second) = lines('merge-base', first, second).first || raise(Refused, "no merge base between #{first} and #{second}")

      def title(sha)
        out, _err, status = ReproVcs.capture('git', '-C', root, 'log', '-1', '--format=%s', "#{sha}^{commit}", '--')
        status.success? && !out.strip.empty? ? out.strip : nil
      end

      def file_at(sha, path)
        out, err, status = ReproVcs.capture('git', '-C', root, 'show', "#{resolve(sha)}:#{path}")
        return out.dup.force_encoding('UTF-8') if status.success?
        return nil if err.match?(/does not exist|exists on disk, but not in/)

        raise Refused, "git show failed: #{err.strip}"
      end

      def with_checkout(sha, parent)
        holder = Dir.mktmpdir('checkout', parent)
        dir = File.join(holder, 'tree')
        added = false
        _out, err, status = ReproVcs.capture('git', '-C', root, 'worktree', 'add', '--detach', dir, sha)
        raise Refused, "git worktree add failed: #{err.strip}" unless status.success?

        added = true
        yield dir
      ensure
        if added
          ReproVcs.capture('git', '-C', root, 'worktree', 'remove', '--force', dir)
          ReproVcs.capture('git', '-C', root, 'worktree', 'prune')
        end
        FileUtils.rm_rf(holder) if holder
      end

      def fingerprint
        status, = ReproVcs.capture('git', '-C', root, 'status', '--porcelain=v1', '-z', '--untracked-files=all')
        diff, = ReproVcs.capture('git', '-C', root, 'diff', 'HEAD', '--binary')
        Digest::SHA256.hexdigest("#{Digest::SHA256.hexdigest(status)}\0#{Digest::SHA256.hexdigest(diff)}")
      end

      private

      def lines(*argv)
        out, err, status = ReproVcs.capture('git', '-C', root, *argv)
        raise Refused, "git #{argv.first} failed: #{err.strip}" unless status.success?

        out.lines.map(&:strip).reject(&:empty?)
      end
    end

    class Jj
      attr_reader :root

      def initialize(root) = @root = root

      def head_rev = '@-'

      def resolve(rev)
        found = lines('log', '--no-graph', '-r', rev, '-T', 'commit_id ++ "\n"', '--ignore-working-copy')
        found.size == 1 ? found.first : raise(Refused, "#{rev.inspect} must resolve to exactly one commit in #{root} (got #{found.size})")
      end

      def parents(sha) = lines('log', '--no-graph', '-r', "#{sha}-", '-T', 'commit_id ++ "\n"', '--ignore-working-copy')

      def title(sha)
        out, _err, status = ReproVcs.capture('jj', '-R', root, 'log', '--no-graph', '-r', "commit_id(#{sha})", '-T', 'description.first_line()', '--ignore-working-copy')
        status.success? && !out.strip.empty? ? out.strip : nil
      end

      def merge_base(first, second)
        found = lines('log', '--no-graph', '-r', "fork_point(#{first} | #{second})", '-T', 'commit_id ++ "\n"', '--ignore-working-copy')
        found.size == 1 ? found.first : raise(Refused, "no single merge base between #{first} and #{second}")
      end

      def file_at(sha, path)
        out, err, status = ReproVcs.capture('jj', '-R', root, 'file', 'show', '--ignore-working-copy', '-r', sha, %(root-file:"#{path}"))
        return out.dup.force_encoding('UTF-8') if status.success?
        return nil if err.match?(/No such path/i)

        raise Refused, "jj file show failed: #{err.strip.lines.first}"
      end

      def with_checkout(sha, parent)
        holder = Dir.mktmpdir('checkout', parent)
        dir = File.join(holder, 'tree')
        name = "review-page-#{SecureRandom.hex(4)}"
        added = true
        _out, err, status = ReproVcs.capture('jj', '-R', root, 'workspace', 'add', '--name', name, '-r', sha, dir)
        raise Refused, "jj workspace add failed: #{err.strip}" unless status.success?

        yield dir
      ensure
        ReproVcs.capture('jj', '-R', root, '--ignore-working-copy', 'workspace', 'forget', name) if added
        FileUtils.rm_rf(holder) if holder
      end

      def fingerprint
        diff, = ReproVcs.capture('jj', '-R', root, 'diff', '--git', '-r', '@', '--color', 'never')
        commit, = ReproVcs.capture('jj', '-R', root, 'log', '--no-graph', '-r', '@', '-T', 'commit_id', '--color', 'never')
        Digest::SHA256.hexdigest("#{Digest::SHA256.hexdigest(diff)}\0#{commit}")
      end

      private

      def lines(*argv)
        out, err, status = ReproVcs.capture('jj', '-R', root, *argv)
        raise Refused, "jj #{argv.first} failed: #{err.strip.lines.first}" unless status.success?

        out.lines.map(&:strip).reject(&:empty?)
      end
    end
  end
end
