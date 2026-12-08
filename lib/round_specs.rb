require 'fileutils'
require_relative 'repro_config'
require_relative 'repro_runner'
require_relative 'repro_store'
require_relative 'repro_vcs'
require_relative 'round'

module GenerateReviewArtifact
  class RoundSpecs
    Refused = Commands::Refused
    RESULTS = { %w[failed passed] => 'red→green', %w[failed failed] => 'still red', %w[passed passed] => 'green', %w[passed failed] => 'green→red',
                %w[absent passed] => 'new, green', %w[absent failed] => 'new, red' }.freeze

    def initialize(state:, paths:, since: nil, head: nil, start: Dir.pwd)
      @state = state
      @paths = paths
      @since = since
      @head = head
      @start = start
    end

    def call
      raise Refused, 'no repro runner configured: set repro.runner (config show --repo)' if Round.config_of(@state).value('repro.runner') == 'none'
      raise ReproUsage, 'round specs needs at least one --spec-path' if @paths.empty?

      @paths.each { ReproStore.check_spec_path!(it) }
      vcs = ReproVcs.locate(Round.repo_of(@state), start: @start, state_checkout: ReproVcs.review_checkout(@state))
      settings = ReproConfig.new(Round.repo_of(@state), checkout: vcs.root).ready!
      review = Round.review_data(@state) || {}
      log = Round.rounds(@state)
      since = vcs.resolve(@since || log['reviewed_head'] || review.dig('pr', 'head_sha') || raise(Refused, "no reviewed head for #{@state.key}"))
      head = vcs.resolve(@head || review.dig('pr', 'head_sha') || raise(Refused, "review-data has no pr.head_sha for #{@state.key}"))
      out_dir = File.join(@state.dir, 'round-specs', Round.next_round(log).to_s)
      FileUtils.mkdir_p(out_dir)
      runner = ReproRunner.new(vcs:, settings:, work_parent: File.join(out_dir, '.work'))
      rows = @paths.each_with_index.map { |path, index| row(vcs, runner, path, index, since, head, out_dir) }
      File.write(File.join(out_dir, 'results.json'), JSON.generate(rows))
      rows
    ensure
      FileUtils.rm_rf(File.join(out_dir, '.work')) if out_dir
    end

    private

    def row(vcs, runner, path, index, since, head, out_dir)
      text = vcs.file_at(head, path) || raise(Refused, "#{path} does not exist at the head #{head[0, 10]}")
      spec_file = File.join(out_dir, "#{index}-spec#{File.extname(path)}")
      File.write(spec_file, text)
      run = ->(label, sha) { runner.run(label: "#{index}-#{label}", rev: label, sha:, spec_path: path, spec_file:, patch: nil, out_dir:) }
      old = vcs.file_at(since, path) ? run.call('since', since) : nil
      new = run.call('head', head)
      statuses = [old ? old['status'] : 'absent', new['status']]
      reasons = { 'old_reason' => old, 'new_reason' => new }.filter_map { |field, side| [field, side['reason']] if side && side['status'] == 'error' }.to_h
      { 'path' => path, 'old' => statuses.first, 'new' => statuses.last, 'result' => RESULTS.fetch(statuses, 'error') }.merge(reasons)
    end
  end
end
