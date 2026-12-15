require 'json'
require 'fileutils'
require 'open3'
require_relative 'github'
require_relative 'repo_config'
require_relative 'repro_config'
require_relative 'repro_vcs'
require_relative 'state'

module GenerateReviewArtifact
  module CheckoutCommand
    Refused = Commands::Refused
    VERBS = %w[up finish].freeze
    MODES = %w[auto command].freeze

    module_function

    def run(arguments, github_for: ->(repo) { GitHub.new(repo) }, start: Dir.pwd)
      verb, *rest = arguments
      raise ReproUsage, "checkout takes one of #{VERBS.join(' ')}" unless VERBS.include?(verb)
      files_only = verb == 'up' && rest.delete('--files-only') ? true : false
      raise ReproUsage, "checkout #{verb} takes one <owner/repo/number | PR URL | number>" unless rest.size == 1

      state = State.new(State.parse_ref(rest.first))
      verb == 'up' ? up(state, github_for, start, files_only:) : finish(state, start)
      0
    end

    def up(state, github_for, start, files_only: false)
      repo = repo_of(state)
      config = RepoConfig.new(repo, checkout: start)
      mode = config.value('review.checkout')
      raise Refused, "review.checkout is #{mode.inspect}, not #{MODES.join(' or ')}" unless MODES.include?(mode)

      pull = github_for.call(repo).rest("pulls/#{number_of(state)}")
      head = { 'ref' => pull.dig('head', 'ref'), 'sha' => pull.dig('head', 'sha') }
      existing = recorded(state)
      if existing && File.directory?(existing['dir'].to_s)
        raise Refused, "#{state.key} is already checked out at #{existing['head_sha']} in #{existing['dir']}: run checkout finish first" unless existing['head_sha'] == head['sha']
        return puts(existing['dir']) if files_only || !existing['files_only']
      elsif existing
        warn "checkout missing: #{existing['dir']} is gone, checking out again"
      end

      files_key = 'review.files_checkout_command' if files_only && mode == 'command' && config.value('review.files_checkout_command')
      dir = mode == 'auto' ? add_worktree(state, repo, head, start) : run_checkout_command(state, config, head, start, files_key || 'review.checkout_command')
      write_record(state, { 'dir' => dir, 'mode' => mode, 'head_sha' => head['sha'], 'head_ref' => head['ref'] }.merge(files_key ? { 'files_only' => true } : {}))
      puts dir
    end

    def finish(state, start)
      existing = recorded(state)
      return warn("no checkout recorded for #{state.key}") unless existing

      dir = existing['dir'].to_s
      if existing['mode'] == 'command'
        run_finish_command(state, existing, start)
        raise Refused, "review.finish_command ran but #{dir} still exists: checkout.json kept" if File.exist?(dir)
      else
        remove_worktree(dir)
      end
      FileUtils.rm_f(record_path(state))
    end

    def add_worktree(state, repo, head, start)
      vcs = ReproVcs.locate(repo, start:)
      git = git_prefix(vcs)
      dir = File.join(state.dir, 'checkout')
      git!(git, 'worktree', 'prune')
      git!(git, 'fetch', RepoConfig.new(repo, checkout: start).remote, "pull/#{number_of(state)}/head")
      _out, _err, status = ReproVcs.capture(*git, 'cat-file', '-e', "#{head['sha']}^{commit}")
      raise Refused, "#{head['sha']} is not in #{vcs.root} after fetching pull/#{number_of(state)}/head: the pull request moved, run checkout up again" unless status.success?

      FileUtils.mkdir_p(state.dir)
      git!(git, 'worktree', 'add', '--detach', dir, head['sha'])
      dir
    end

    def remove_worktree(dir)
      return unless File.directory?(dir)

      common, err, status = ReproVcs.capture('git', '-C', dir, 'rev-parse', '--path-format=absolute', '--git-common-dir')
      raise Refused, "#{dir} is not a git worktree: #{err.strip}" unless status.success?

      git = ['git', '--git-dir', common.strip]
      git!(git, 'worktree', 'remove', '--force', dir)
      git!(git, 'worktree', 'prune')
    end

    def git_prefix(vcs)
      return ['git', '-C', vcs.root] if vcs.is_a?(ReproVcs::Git)

      out, _err, status = ReproVcs.capture('jj', '-R', vcs.root, 'git', 'root')
      raise Refused, "#{vcs.root} is a jj repository with no git backend" unless status.success? && !out.strip.empty?

      ['git', '--git-dir', File.expand_path(out.strip, vcs.root)]
    end

    def git!(prefix, *args)
      out, err, status = ReproVcs.capture(*prefix, *args)
      raise Refused, "git #{args.first} failed: #{err.strip}" unless status.success?

      out
    end

    def run_checkout_command(state, config, head, start, key)
      argv = config.value(key) || raise(Refused, 'review.checkout is command but review.checkout_command is not set (config show --repo)')
      out = capture_command(fill(argv, values(state, head)), start, key, config.value('review.checkout_timeout'))
      line = out.lines.map(&:strip).reject(&:empty?).last
      dir = line && File.expand_path(line, start)
      raise Refused, "#{key} printed #{line.inspect} as its last line, which is not a directory" unless dir && File.directory?(dir)

      dir
    end

    def run_finish_command(state, existing, start)
      config = RepoConfig.new(repo_of(state), checkout: start)
      argv = config.value('review.finish_command')
      return unless argv

      head = { 'ref' => existing['head_ref'], 'sha' => existing['head_sha'] }
      capture_command(fill(argv, values(state, head).merge('dir' => existing['dir'].to_s)), start, 'review.finish_command', config.value('review.checkout_timeout'))
    end

    def capture_command(argv, start, name, timeout)
      Open3.popen3(*argv, chdir: start, pgroup: true) do |stdin, stdout, stderr, waiter|
        stdin.close
        out = Thread.new { stdout.read }
        sink = $stderr
        err = Thread.new do
          loop { sink.print(stderr.readpartial(4096)) }
        rescue EOFError
          nil
        end
        unless waiter.join(timeout)
          [0, 0.2].each do |pause|
            sleep pause
            Process.kill(pause.zero? ? 'TERM' : 'KILL', -waiter.pid)
          rescue Errno::ESRCH
            nil
          end
          err.join
          raise Refused, "#{name} timed out after #{timeout} s (review.checkout_timeout)"
        end
        err.join
        status = waiter.value
        raise Refused, "#{name} exited #{status.exitstatus || status.termsig}" unless status.success?

        out.value
      end
    rescue SystemCallError => e
      raise Refused, "#{name} could not start: #{e.message}"
    end

    def values(state, head)
      owner, repo, number = state.key.split('/')
      { 'key' => state.key, 'owner' => owner, 'repo' => repo, 'number' => number, 'head_ref' => head['ref'].to_s, 'head_sha' => head['sha'].to_s }
    end

    def fill(argv, values) = argv.map { |arg| arg.gsub(/\{(\w+)\}/) { values.fetch(Regexp.last_match(1)) { Regexp.last_match(0) } } }

    def record_path(state) = File.join(state.dir, 'checkout.json')

    def recorded(state)
      data = JSON.parse(File.read(record_path(state)))
      data.is_a?(Hash) ? data : nil
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    def write_record(state, data)
      FileUtils.mkdir_p(state.dir)
      tmp = "#{record_path(state)}.#{Process.pid}.#{rand(1_000_000)}"
      File.write(tmp, "#{JSON.pretty_generate(data)}\n")
      File.rename(tmp, record_path(state))
    end

    def repo_of(state) = state.key.split('/').first(2).join('/')

    def number_of(state) = state.key.split('/').last
  end
end
