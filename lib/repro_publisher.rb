require 'json'
require 'open3'
require 'time'
require 'tmpdir'
require 'fileutils'
require_relative 'github'
require_relative 'local_terms'
require_relative 'registry'
require_relative 'repo_config'
require_relative 'repro_store'
require_relative 'repro_vcs'
require_relative 'run_file'
require_relative 'state'

module GenerateReviewArtifact
  class ReproPublisher
    class PushFailed < ReproPublisherError; end

    LABEL_ORDER = %w[subject unchanged sensitive parent base head].freeze
    ISSUE_REF = %r{(?:^|[^[:alnum:]_&])#\d|GH-\d|[[:alnum:]_.-]+/[[:alnum:]_.-]+#\d}
    HEAD_STATES = { 'same' => 'gives the same result', 'changed' => 'gives a different result', 'unknown' => 'is unknown' }.freeze
    TITLE_MAX = 72
    HINTS = %w[git jj].freeze

    Context = Struct.new(:repo, :state, :id, :git, :vcs, :config, :prefix, :tmp, keyword_init: true)

    class GitDir
      attr_reader :dir

      def initialize(dir, root)
        @dir = dir
        @root = root
      end

      def try(*argv, env: {}, input: nil)
        Open3.capture3(env, 'git', '--git-dir', @dir, *argv, stdin_data: input.to_s, chdir: @root)
      rescue Errno::ENOENT
        raise ReproPublisherError, 'git is not installed'
      end

      def run(*argv, env: {}, input: nil)
        out, err, status = try(*argv, env:, input:)
        raise ReproPublisherError, "git #{argv.first} failed: #{err.strip}" unless status.success?

        out
      end
    end

    def initialize(repo, start: Dir.pwd, login: -> { GitHub.run_gh(%w[api user -q .login], nil).strip })
      @repo = repo
      @start = start
      @login = login
    end

    def preview(number, finding)
      with_build(number, finding) do |built|
        built.checks
        built.preview
      end
    end

    def publish(number, finding, sha)
      raise ReproPublisherError, 'publish needs the 40-character commit that preview printed' unless sha.to_s.match?(/\A\h{40}\z/)

      with_build(number, finding) do |built|
        raise ReproPublisherError, "the commit would be #{built.sha}, not the previewed #{sha}; preview again" unless built.sha == sha

        built.checks
        built.push
        append(number, finding, built)
      end
    end

    def clean(number, dry_run: false)
      context = context(number, nil)
      refs = repro_refs(context, number)
      return refs if refs.empty? || dry_run

      _out, err, status = context.git.try('push', '--quiet', 'origin', '--delete', *refs)
      raise PushFailed, "deleting the repro branches of #{number} failed: #{err.strip}" unless status.success?
      raise PushFailed, "origin still has repro branches for #{number} after the delete" unless repro_refs(context, number).empty?

      refs
    rescue Commands::Refused => e
      raise ReproPublisherError, e.message
    end

    def run_name(label, removal:) = RunFile.name(label, removal:)

    def site_record(record, repo_url:) = RunFile.site_record(record, repo_url:)

    private

    def context(number, id)
      state = State.new("#{@repo}/#{number}")
      vcs = ReproVcs.locate(@repo, start: @start, state_checkout: state.checkout_dir)
      config = RepoConfig.new(@repo, checkout: vcs.root)
      Context.new(repo: @repo, state:, id:, vcs:, config:, git: GitDir.new(git_dir(vcs), vcs.root), prefix: prefix(config))
    end

    def with_build(number, finding)
      ReproStore.check_id!(finding)
      context = context(number, finding)
      Dir.mktmpdir('repro-publish') do |tmp|
        context.tmp = tmp
        yield Build.new(context).call
      end
    rescue Commands::Refused => e
      raise ReproPublisherError, e.message
    end

    def git_dir(vcs)
      if File.exist?(File.join(vcs.root, '.git'))
        out, err, status = ReproVcs.capture('git', '-C', vcs.root, 'rev-parse', '--absolute-git-dir')
        raise ReproPublisherError, "git rev-parse failed: #{err.strip}" unless status.success?
      else
        out, _err, status = ReproVcs.capture('jj', '-R', vcs.root, 'git', 'root')
        raise ReproPublisherError, 'this jj repo has no git backend' unless status.success? && !out.strip.empty?
      end
      File.expand_path(out.strip, vcs.root)
    end

    def prefix(config)
      value = config.value('repro.publish.branch_prefix') || "#{login}/repro/"
      value.end_with?('/') ? value : "#{value}/"
    end

    def login = (@login_value ||= @login.call)

    def repro_refs(context, number)
      base = "refs/heads/#{context.prefix}#{number}/"
      out = context.git.run('ls-remote', 'origin', "#{base}*")
      out.lines.map { it.split("\t").last.to_s.strip }.grep(/\A#{Regexp.escape(base)}[a-z0-9-]+-\d+\z/)
    end

    def append(number, finding, built)
      state = State.new("#{@repo}/#{number}")
      record = ReproStore.load_record(state, finding)
      entry = built.entry.merge('at' => Time.now.utc.iso8601)
      record = record.merge('published' => Array(record['published']) + [entry])
      ReproStore.write_record(state, finding, record)
      record
    end

    class Build
      Error = ReproPublisherError

      def initialize(context)
        @c = context
        @state = context.state
        @id = context.id
        @git = context.git
      end

      def call
        load_record
        load_meta
        load_settings
        write_files
        build_commits
        self
      end

      attr_reader :sha

      def preview
        { 'branch' => @branch, 'sha' => @sha, 'parent' => @subject, 'title' => @title, 'message' => @message,
          'commit_url' => "#{repo_url}/commit/#{@sha}", 'verdict' => @record['verdict'],
          'runs' => @labels.to_h { [it, @record['runs'][it].slice('commit', 'status')] },
          'files' => @paths.map { { 'path' => it, 'blob' => @blobs[it], 'url' => "#{repo_url}/blob/#{@sha}/#{it}" } },
          'removal' => @p0 && { 'sha' => @p0, 'title' => @removal_title, 'commit_url' => "#{repo_url}/commit/#{@p0}" } }
      end

      def entry
        { 'sha' => @sha, 'branch' => @branch, 'subject' => @subject, 'title' => @title, 'files' => @paths, 'spec_digest' => ReproStore.spec_digest(@record) }
          .merge(@p0 ? { 'removal' => { 'sha' => @p0, 'title' => @removal_title } } : {})
      end

      def checks
        check_terms
        check_refs
        check_origin
        check_command
      end

      def push
        ref = "refs/heads/#{@branch}"
        refuse("#{ref} already exists on origin; a published branch is never moved") unless @git.run('ls-remote', 'origin', ref).strip.empty?
        _out, err, status = @git.try('push', '--quiet', 'origin', "#{@sha}:#{ref}")
        raise PushFailed, "push of #{@sha} to #{ref} failed: #{err.strip}" unless status.success?

        raise PushFailed, "origin's #{ref} is not #{@sha} after the push" unless @git.run('ls-remote', 'origin', ref).split("\t").first == @sha
      end

      private

      def refuse(text) = raise(Error, text)

      def removal? = @record['mode_kind'] == 'removal'

      def number = @state.key.split('/').last

      def repo_url = "https://github.com/#{@c.repo}"

      def setting(key) = @c.config.value("repro.publish.#{key}")

      def load_record
        @record = ReproStore.load_record(@state, @id) || refuse("no repro record for #{@id} on #{@state.key}")
        @subject = @record['subject'].to_s
        refuse("#{@id}: the record has no subject commit (an old record); run it again with repro run") unless @subject.match?(/\A\h{40}\z/)
        refuse("#{@id}: the record must name exactly one spec path") unless Array(@record['spec_paths']).size == 1
        @spec_path = @record['spec_paths'].first
        ReproStore.check_spec_path!(@spec_path)
        refuse("#{@id}: the record has no spec_text") unless @record['spec_text'].is_a?(String) && !@record['spec_text'].empty?
        refuse("#{@id}: the verdict is #{@record['verdict']}; only a run repro is published") unless %w[reproduced not_reproduced could_not_check].include?(@record['verdict'])
        refuse("the subject #{@subject} is not in the repository") unless @git.try('cat-file', '-e', "#{@subject}^{commit}")[2].success?
        @ran_at = ran_at
        @labels = @record['runs'].reject { |label, run| label == 'x' || run.nil? }.keys.sort_by { [LABEL_ORDER.index(it) || LABEL_ORDER.size, it] }
        refuse("#{@id}: the record has no subject run") unless @labels.include?('subject')
        @branch = "#{@c.prefix}#{number}/#{@id}-#{Array(@record['published']).size + 1}"
        refuse("#{@branch} is not a valid branch name") unless system('git', 'check-ref-format', "refs/heads/#{@branch}", out: File::NULL, err: File::NULL)
      end

      def ran_at
        Time.iso8601(@record['at'].to_s)
      rescue ArgumentError
        refuse("#{@id}: the record has no valid 'at' time")
      end

      def load_meta
        meta = ReproStore.meta(@state, @id) || {}
        @title = meta['title'].to_s.strip
        refuse("no title: repro edit #{@state.key} #{@id} --title \"...\"") if @title.empty?
        refuse("the title is #{@title.length} characters (max #{TITLE_MAX}): #{@title}") if @title.length > TITLE_MAX
        @claim = meta['claim'].to_s.strip
        return unless removal?

        @removal_title = @record.dig('removal', 'title').to_s.strip
        refuse("the removal title is empty or over #{TITLE_MAX} characters: #{@removal_title.inspect}") if @removal_title.empty? || @removal_title.length > TITLE_MAX
        @removal_claim = @record.dig('removal', 'claim').to_s.strip
        @patch = ReproStore.patch_file(@state, @id, :without_patch)&.then { File.read(it) } || refuse("#{@id}: there is no without patch; repro edit --without-patch, then run it again")
        stored = @record.dig('removal', 'patch')
        refuse("#{@id}: the without patch changed since the run; run it again with --without") if stored && stored != @patch
      end

      def load_settings
        @skip_ci = setting('skip_ci') != false
        @trailers = Array(setting('trailers'))
        @hints = Array(setting('run_hints'))
        refuse("repro.publish.run_hints takes #{HINTS.join(' or ')}, not #{(@hints - HINTS).join(', ')}") unless (@hints - HINTS).empty?
        @check = setting('check_command')
        refuse('repro.publish.check_command must be a non-empty list of strings') if @check && !(@check.is_a?(Array) && @check.any? && @check.all?(String))
      end

      def write_files
        @files = { @spec_path => @record['spec_text'] }
        @labels.each { @files["repro-runs/#{it}.md"] = RunFile.new(@record, it, repo_url:).to_s }
        @paths = @files.keys
        @message = message
        @removal_message = removal_message if removal?
        @disk = @files.keys.to_h do |path|
          file = File.join(@c.tmp, 'files', path)
          FileUtils.mkdir_p(File.dirname(file))
          File.write(file, @files[path])
          [path, file]
        end
        @message_file = File.join(@c.tmp, 'message')
        File.write(@message_file, @message)
        return unless removal?

        @removal_message_file = File.join(@c.tmp, 'message-removal')
        File.write(@removal_message_file, @removal_message)
        @patch_file = File.join(@c.tmp, 'removal.patch')
        File.write(@patch_file, @patch)
      end

      def message
        footer = [('[skip ci]' if @skip_ci), "Repro: pr-#{number} #{@id}", *@trailers].compact.join("\n")
        paragraphs([@title, @claim, ["Ran #{@labels.map { run_line(it) }.join(', ')}. #{judged}", *hint_lines].join("\n"), footer])
      end

      def removal_message
        paragraphs([@removal_title, @removal_claim, [('[skip ci]' if @skip_ci), *@trailers].compact.join("\n")])
      end

      def paragraphs(list) = "#{list.reject { it.nil? || it.empty? }.join("\n\n")}\n"

      def run_line(label)
        run = @record['runs'][label]
        expected = @record.dig('expect', label)
        "#{RunFile.name(label, removal: removal?)} #{run['commit'].to_s[0, 10]} #{run['status']}#{expected.nil? ? '' : " (expected #{expected})"}"
      end

      def judged
        head = @record['head_state'] ? "; tip of PR #{HEAD_STATES.fetch(@record['head_state'], @record['head_state'])}" : ''
        return "#{removal_verdict}#{head}." if removal?

        control = @record['control'] && @record['control'] != 'none' ? "; control #{@record['control']}" : ''
        "Verdict: #{@record['verdict']}#{control}#{head}."
      end

      def removal_verdict
        said = case @record['verdict']
               when 'reproduced'
                 @record['sensitivity'] == 'shown' ? "Passes without it, and fails when #{@record.dig('breaks', 'title')} is also removed" : 'Passes without it; the spec was not shown able to fail'
               when 'not_reproduced' then 'Fails without it, so the code is needed'
               else 'Could not be checked'
               end
        sanity = { 'broke' => '; the spec also fails on the commit as it is', 'errored' => '; the run on the commit as it is errored' }.fetch(@record['sanity'], '')
        "#{said}#{sanity}"
      end

      def hint_lines
        return [] if @hints.empty?

        fetch = { 'git' => "git fetch origin #{@branch} && git switch --detach FETCH_HEAD", 'jj' => "jj git fetch -b #{@branch} && jj new #{@branch}@origin" }
        command = @record['display_command'].to_s.strip.empty? ? nil : @record['display_command']
        ["Run it with #{@hints.join(' or ')}:", *@hints.map { [fetch.fetch(it), command].compact.join(' && ') }]
      end

      def identity
        out, err, status = @git.try('var', 'GIT_COMMITTER_IDENT')
        match = status.success? && out.strip.match(/\A(.*) <(.*)> \d+ [+-]\d{4}\z/)
        return match.captures if match

        refuse("no git identity to commit as: #{err.strip}") unless @c.vcs.is_a?(ReproVcs::Jj)
        %w[name email].map do |key|
          value, _err, found = ReproVcs.capture('jj', '-R', @c.vcs.root, 'config', 'get', "user.#{key}")
          found.success? && !value.strip.empty? ? value.strip : refuse('no git or jj identity to commit as')
        end
      end

      def commit(tree, parent, text)
        name, email = (@identity ||= identity)
        date = "#{@ran_at.to_i} +0000"
        env = { 'GIT_AUTHOR_NAME' => name, 'GIT_AUTHOR_EMAIL' => email, 'GIT_AUTHOR_DATE' => date,
                'GIT_COMMITTER_NAME' => name, 'GIT_COMMITTER_EMAIL' => email, 'GIT_COMMITTER_DATE' => date }
        @git.run('commit-tree', tree, '-p', parent, '-F', '-', env:, input: text).strip
      end

      def removal_tree
        env = { 'GIT_INDEX_FILE' => File.join(@c.tmp, 'index-removal') }
        @git.run('read-tree', @subject, env:)
        _out, err, status = @git.try('apply', '--cached', '--whitespace=nowarn', '-', env:, input: @patch)
        refuse("the without patch does not apply to #{@subject}: #{err.strip}") unless status.success?
        @git.run('write-tree', env:).strip
      end

      def files_tree(base)
        env = { 'GIT_INDEX_FILE' => File.join(@c.tmp, 'index') }
        @git.run('read-tree', base, env:)
        @blobs = @files.to_h do |path, text|
          blob = @git.run('hash-object', '-w', '--no-filters', '--stdin', input: text).strip
          @git.run('update-index', '--add', '--cacheinfo', "100644,#{blob},#{path}", env:)
          [path, blob]
        end
        @git.run('write-tree', env:).strip
      end

      def build_commits
        base = @subject
        if removal?
          @p0 = commit(removal_tree, @subject, @removal_message)
          base = @p0
        end
        @sha = commit(files_tree(base), base, @message)
      end

      def check_terms
        entries = { 'message' => @message, **@files }
        entries['removal message'] = @removal_message if removal?
        entries['removal patch'] = @patch if removal?
        problems = LocalTerms.problems(entries, LocalTerms.load, -> { '' })
        refuse("publish checks failed: #{problems.join('; ')}") if problems.any?
      end

      def check_refs
        [@message, @removal_message].compact.each do |text|
          found = text[ISSUE_REF]
          refuse("the message would link an issue or PR (#{found.strip}), which adds a timeline event") if found
        end
      end

      def check_origin
        missing = @git.run('rev-list', @subject, '--not', '--remotes=origin').lines.map(&:strip).reject(&:empty?)
        refuse("the subject or a commit under it is not on origin (first: #{missing.first}); git fetch origin, or push it first") if missing.any?
      end

      def check_command
        return unless @check

        runs = [[@message_file, @disk.values]]
        runs << [@removal_message_file, [@patch_file]] if removal?
        runs.each do |message_file, files|
          out, err, status = ReproVcs.capture(*@check, message_file, *files, chdir: @c.vcs.root)
          refuse("#{@check.first} refused: #{(err.strip.empty? ? out : err).strip}") unless status.success?
        end
      end
    end
  end
end
