require 'json'
require 'fileutils'
require 'time'
require_relative 'repro_config'
require_relative 'repro_judge'
require_relative 'repro_runner'
require_relative 'repro_store'
require_relative 'repro_vcs'

module GenerateReviewArtifact
  class ReproRun
    Refused = Commands::Refused
    LABELS = { 'change' => %w[subject parent head], 'first' => %w[subject parent head], 'head' => %w[subject base],
               'base' => %w[subject head], 'removal' => %w[subject unchanged sensitive head] }.freeze
    DEFAULTS = { 'change' => { 'subject' => 'fail', 'parent' => 'any' }, 'first' => { 'subject' => 'fail', 'parent' => 'any' },
                 'head' => { 'subject' => 'fail', 'base' => 'pass' }, 'base' => { 'subject' => 'fail' },
                 'removal' => { 'subject' => 'pass', 'unchanged' => 'pass' } }.freeze
    EXPECT = /\A([a-z]+)=(pass|fail|error|any)\z/
    REMOVAL_TITLE = 'Remove the code under test'.freeze
    BREAKS_TITLE = 'Also remove the mechanism that would still do the job'.freeze

    def self.mode_of(on, without)
      raise ReproUsage, '--without makes no run on --on base' if without && on == 'base'

      %w[head base first].include?(on) ? on : 'change'
    end

    def self.expectations(mode, on, expects)
      expect = DEFAULTS.fetch(mode).dup
      expects.each do |text|
        match = EXPECT.match(text) || raise(ReproUsage, "--expect takes <run>=pass|fail|error|any: #{text.inspect}")
        label, value = match.captures
        raise ReproUsage, "--on #{on} makes no '#{label}' run (runs: #{LABELS.fetch(mode).join(' ')})" unless LABELS.fetch(mode).include?(label)
        raise ReproUsage, 'the subject run needs pass, fail or error, not any' if label == 'subject' && value == 'any'

        expect[label] = value
      end
      expect
    end

    def initialize(state:, id:, repo:, options:, start: Dir.pwd, site: nil, write: true)
      @state = state
      @id = id
      @repo = repo
      @options = options
      @start = start
      @site = site
      @write = write
    end

    def call
      on = @options[:on] || raise(ReproUsage, 'repro run needs --on')
      return fix_check if on == 'fix'

      @without = @options[:without] || false
      @mode = self.class.mode_of(on, @without)
      @expect = self.class.expectations(@without ? 'removal' : @mode, on, Array(@options[:expect]))
      ReproStore.check_id!(@id)
      @vcs = ReproVcs.locate(@repo, start: @start, state_checkout: ReproVcs.review_checkout(@state))
      @settings = ReproConfig.new(@repo, checkout: @vcs.root).ready!
      @meta = ReproStore.meta(@state, @id) || raise(Refused, "no reproduction #{@id} on #{@state.key}; create it with repro new")
      @patches = ReproStore::PATCHES.keys.to_h { [it, ReproStore.patch_file(@state, @id, it)] }
      check_removal_inputs!
      @review = review_data
      resolve(on)
      record = execute(on)
      [record, @write ? ReproStore.write_record(@state, @id, record) : nil]
    end

    private

    def fix_check
      raise ReproUsage, '--without and --expect make no run on --on fix' if @options[:without] || Array(@options[:expect]).any?

      ReproStore.check_id!(@id)
      @meta = ReproStore.meta(@state, @id) || raise(Refused, "no reproduction #{@id} on #{@state.key}; create it with repro new")
      old = reproducing_record
      @vcs = ReproVcs.locate(@repo, start: @start, state_checkout: ReproVcs.review_checkout(@state))
      @settings = ReproConfig.new(@repo, checkout: @vcs.root).ready!
      @review = review_data
      head = @options[:head] || need_review('the head').dig('pr', 'head_sha') || raise(Refused, 'review-data has no pr.head_sha')
      head_id = @vcs.resolve(head)
      head_rev = @options[:head] || 'head'
      now = stage(File.join(ReproStore.item(@state, @id), 'fix-runs', head_id)) { { 'now' => one('now', head_rev, head_id) } }['now']
      check, path = ReproStore.add_fix_check(@state, @id, old, head_id, now)
      [{ 'head' => head_id, 'was' => old['subject'], 'result' => check['result'], 'ran' => %w[passed failed].include?(now['status']), 'reason' => check['reason'] }, path]
    end

    def reproducing_record
      local = ReproStore.load_record(@state, @id)
      return checkable(local) if local && local['verdict'] == 'reproduced'

      page = Reproduction.runner_records(@site&.docs(@state.key, 'reproduction')&.map { it['data'] })[@id]
      raise Refused, "no reproduced record for #{@id} on #{@state.key}; run repro run --on <commit> first" unless page && page['verdict'] == 'reproduced'

      record = checkable(page.except('run_files'))
      ReproStore.write_record(@state, @id, record)
      puts "#{@id}: restored the reproduced record from the page"
      record
    end

    def checkable(record)
      raise Refused, "#{@id} is a removal repro; a fix check runs plain repros only" if record['mode_kind'] == 'removal'
      raise Refused, "#{@id} did not expect its subject to fail, so there is no failure to check a fix against" unless record.dig('expect', 'subject') == 'fail'
      return record if File.read(ReproStore.spec_file(@state, @id)) == record['spec_text']

      raise Refused, "the spec for #{@id} changed since it reproduced at #{record['subject'].to_s[0, 10]}; run repro run --on #{record['subject']} again first"
    end

    def check_removal_inputs!
      return unless @without

      raise Refused, "--without needs a without patch for #{@id} (repro edit --without-patch)" unless @patches[:without_patch]
      raise Refused, '--expect sensitive needs a breaks patch (repro edit --breaks-patch)' if @options[:expect].to_a.any? { it.start_with?('sensitive=') } && !@patches[:breaks_patch]
    end

    def review_data
      file = File.join(@state.dir, 'build', 'review-data.json')
      File.file?(file) ? JSON.parse(File.read(file)) : nil
    end

    def need_review(what)
      @review || raise(Refused, "#{what} needs a built review (review-page build) or the explicit option")
    end

    def resolve(on)
      @head_rev = @options[:head] || 'head'
      head = @options[:head] || need_review('the head').dig('pr', 'head_sha') || raise(Refused, 'review-data has no pr.head_sha')
      @head_id = @vcs.resolve(head)
      @base_id = nil
      @subject_rev = on
      unless @mode == 'change'
        base = @options[:base] || need_review('the base').dig('pr', 'merge_base') || raise(Refused, 'review-data has no pr.merge_base')
        @base_id = @vcs.merge_base(@vcs.resolve(base), @head_id)
        raise Refused, "the base and the head are the same commit #{@head_id}" if @base_id == @head_id
      end
      @subject_id = subject_id(on)
    end

    def subject_id(on)
      case on
      when 'head'
        @subject_rev = @head_rev
        @head_id
      when 'base'
        @subject_rev = 'base'
        @base_id
      when 'first'
        @subject_rev = 'first commit'
        first = Array(need_review('first').dig('commits')).first
        @vcs.resolve(first && first['sha'] || raise(Refused, 'review-data has no commits'))
      else @vcs.resolve(on)
      end
    end

    def level
      return 'unit' unless @settings.classifier == 'rspec'

      path = @meta['spec_path']
      path.start_with?('spec/requests/') ? 'request' : (path.start_with?('spec/system/') ? 'system' : 'unit')
    end

    def execute(on)
      item = ReproStore.item(@state, @id)
      return record(on, stage(File.join(item, 'fix-runs', @subject_id)) { mode_runs }) unless @write

      earlier = ReproStore.load_record(@state, @id)
      attempt = nil
      stage(lambda { |runs|
        attempt = record(on, runs)
        File.join(item, keep?(earlier, attempt) ? 'failed-runs' : 'runs')
      }) { mode_runs }
      keep?(earlier, attempt) ? kept(earlier, attempt, File.join(item, 'failed-runs')) : attempt
    end

    def mode_runs = @without ? removal_runs : plain_runs

    def keep?(earlier, attempt) = attempt['verdict'] == 'could_not_check' && %w[reproduced not_reproduced].include?(earlier&.dig('verdict'))

    def kept(earlier, attempt, dir)
      earlier.merge('failed_attempt' => { 'at' => attempt['at'], 'on' => attempt['on'], 'subject' => attempt['subject'],
                                          'reason' => attempt.dig('runs', 'subject', 'reason'), 'runs' => dir })
    end

    def stage(final)
      spec_file = ReproStore.spec_file(@state, @id)
      repro_dir = ReproStore.root(@state)
      FileUtils.mkdir_p(repro_dir)
      work = File.join(repro_dir, ".#{@id}.work")
      runs_tmp = Dir.mktmpdir(".#{@id}.runs.", repro_dir)
      runner = ReproRunner.new(vcs: @vcs, settings: @settings, work_parent: work)
      @run_args = { spec_path: @meta['spec_path'], spec_file:, out_dir: runs_tmp, runner:, command: @settings.reproduction_command(@meta['command']) }
      runs = yield
      final = final.call(runs) if final.respond_to?(:call)
      relocate(runs, runs_tmp, final)
      FileUtils.mkdir_p(File.dirname(final))
      FileUtils.rm_rf(final)
      File.rename(runs_tmp, final)
      runs_tmp = nil
      runs
    ensure
      FileUtils.rm_rf(work) if work
      FileUtils.rm_rf(runs_tmp) if runs_tmp
    end

    def relocate(runs, from, to)
      runs.each_value { |run| run['json'] = run['json'].sub(from, to) if run && run['json'] }
    end

    def one(label, rev, sha, patch = nil)
      args = @run_args
      args[:runner].run(label:, rev:, sha:, spec_path: args[:spec_path], spec_file: args[:spec_file], patch:, out_dir: args[:out_dir], command: args[:command])
    end

    def plain_runs
      runs = { 'subject' => one('subject', @subject_rev, @subject_id) }
      if %w[change first].include?(@mode)
        parents = @vcs.parents(@subject_id)
        runs['parent'] = parents.size == 1 ? one('parent', "#{@subject_rev}-", parents.first) : error_run("#{@subject_rev}-", "X has #{parents.size} parents")
      end
      runs['head'] = @head_id == @subject_id ? nil : one('head', @head_rev, @head_id) unless @mode == 'head'
      runs['base'] = one('base', 'base', @base_id) if @mode == 'head'
      runs
    end

    def removal_runs
      without = @patches[:without_patch]
      runs = { 'subject' => one('subject', "#{@subject_rev}, code removed", @subject_id, without),
               'unchanged' => one('unchanged', @subject_rev, @subject_id) }
      if @patches[:breaks_patch]
        runs['sensitive'] = one('sensitive', "#{@subject_rev}, code removed and mechanism broken", @subject_id, combined_patch)
      end
      runs['head'] = @head_id == @subject_id ? nil : one('head', "#{@head_rev}, code removed", @head_id, without)
      runs
    end

    def combined_patch
      file = File.join(@run_args[:out_dir], 'combined.patch')
      File.write(file, @patches.values_at(:without_patch, :breaks_patch).map { File.read(it).chomp }.join("\n") << "\n")
      file
    end

    def error_run(rev, reason) = { 'rev' => rev, 'commit' => nil, 'status' => 'error', 'exit' => 0, 'examples' => 0, 'failures' => [], 'reason' => reason, 'tail' => '' }

    def removal_extra
      patch = ->(name) { File.read(@patches[name]) }
      shape = ->(name, title, claim) { { 'change_id' => nil, 'commit_id' => nil, 'title' => title, 'claim' => claim, 'tree' => nil, 'patch' => patch.call(name), 'paths' => ReproStore.paths_of(patch.call(name)) } }
      { 'mode_kind' => 'removal',
        'removal' => shape.call(:without_patch, @meta['removal_title'] || REMOVAL_TITLE, @meta['claim'].to_s),
        'breaks' => @patches[:breaks_patch] ? shape.call(:breaks_patch, @meta['breaks_title'] || BREAKS_TITLE, '') : nil }
    end

    def record(on, runs)
      expect = @without && @patches[:breaks_patch] ? @expect.merge('sensitive' => @expect['sensitive'] || 'fail') : @expect
      judged = @without ? ReproJudge.judge_removal(runs, expect) : ReproJudge.judge(runs, expect)
      { 'finding' => @id, 'pr' => @state.key.split('/').last.to_i, 'pr_head' => @head_id, 'on' => on, 'subject' => @subject_id, 'commit_x' => @subject_id,
        'base' => @base_id, 'change_id' => nil, 'commit_id' => nil, 'spec_paths' => [@meta['spec_path']],
        'spec_text' => File.read(ReproStore.spec_file(@state, @id)), 'level' => level, 'runs' => runs.merge('x' => runs['subject']), 'expect' => expect }
        .merge(judged).merge(@without ? removal_extra : {})
        .merge('at' => Time.now.utc.iso8601, 'display_command' => @settings.display_command(@meta['spec_path'], @meta['command']), 'runner' => @settings.runner)
    end
  end
end
