require_relative 'repro_fixture'
require_relative '../fix_command'

class FixPlanTest < Minitest::Test
  Fix = GenerateReviewArtifact::FixCommand
  Store = GenerateReviewArtifact::ReproStore
  KEY = 'acme/shop/7'.freeze
  SHAS = %w[1 2 3 4].map { it * 40 }.freeze
  HEAD = SHAS[3]
  URL = 'https://shop-pr-7.example.test'.freeze
  STEPS = '1. Open the cart'.freeze

  def setup
    @site = FakeSite.new
    data = { 'commits' => SHAS.first(3).map { { 'sha' => it } }, 'head' => { 'sha' => HEAD } }
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) })
    @dir = Dir.mktmpdir
    @saved_state_home = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = File.join(@dir, 'state')
    @state = GenerateReviewArtifact::State.new(KEY)
    app
  end

  def teardown
    @saved_state_home ? ENV['XDG_STATE_HOME'] = @saved_state_home : ENV.delete('XDG_STATE_HOME')
    FileUtils.remove_entry(@dir)
  end

  def app(url: URL, sha: HEAD, reason: nil)
    @site.touch(KEY, 'review/meta', { 'pr' => { 'review_app' => { 'url' => url, 'sha' => sha, 'reason' => reason }.compact } })
  end

  def seed(id, **data)
    @site.touch(KEY, "findings/#{id}", { 'source' => 'claude', 'file' => 'a.rb', 'line' => 3, 'subject' => id, 'decision' => 'open', 'behavior_claim' => true, 'commit' => SHAS[0] }.merge(data.transform_keys(&:to_s)))
  end

  def reproduced(id = 'f1', **extra)
    Store.write_record(@state, id, { 'finding' => id, 'verdict' => 'reproduced', 'subject' => SHAS[0], 'expect' => { 'subject' => 'fail' } }.merge(extra.transform_keys(&:to_s)))
  end

  def fix_check(id = 'f1', result: 'fixed', head: HEAD)
    Store.write_fix(@state, id, { 'was' => { 'sha' => SHAS[0] }, 'checks' => { head => { 'result' => result } } })
  end

  def fixwalk(id = 'f1', head: HEAD) = @site.touch(KEY, "fixwalk/#{id}", { 'head' => head, 'status' => 'fixed' })

  def check(id = 'f1', verdict: 'conflict', decided_by: %w[spec reading], head: HEAD, walk: 'none')
    @site.touch(KEY, "check/#{id}", { 'head' => head, 'verdict' => verdict, 'decided_by' => decided_by, 'rungs' => { 'walk' => { 'status' => walk } } })
  end

  def plan(*args) = capture_io { Fix.run(['plan', KEY, *args], site: @site) }.first

  def rows(*args) = JSON.parse(plan('--json', *args))['findings']

  def actions(*args) = rows(*args).to_h { [it['id'], it['action']] }

  def reproduction(id = 'f1', name: 'script', verdict: 'reproduced', fix: nil)
    @site.touch(KEY, "reproduction/#{id}-#{name}", { 'finding' => id, 'name' => name, 'verdict' => verdict, 'fix' => fix }.compact)
  end

  def test_a_reproduced_reproduction_without_a_fix_result_at_the_head_is_re_run
    seed('f1', tag: 'blocking')
    reproduction
    reproduction(name: 'app', verdict: 'not_reproduced')

    row = rows.first
    assert_equal 'spec', row['action']
    assert_equal "re-run reproduction script at #{HEAD}, then: review-page reproduction fix #{KEY} f1 --head #{HEAD} --result fixed|partly|not_fixed|cant_tell", row['command']
  end

  def test_a_fix_result_on_a_reproduction_at_the_head_moves_on_to_a_reading
    seed('f1')
    reproduction(fix: { HEAD => { 'result' => 'fixed' } })
    reproduction(name: 'app', fix: { SHAS[2] => { 'result' => 'not_fixed' } })

    assert_equal 'read', actions['f1']
  end

  def test_several_reproduced_reproductions_are_named_in_the_command
    seed('f1')
    reproduction
    reproduction(name: 'app')

    assert_includes rows.first['command'], 're-run reproduction app, script at'
    assert rows.first['command'].end_with?('--name app|script')
  end

  def test_a_spec_repro_keeps_its_own_command_beside_a_reproduction
    seed('f1')
    reproduced
    reproduction

    assert_equal "review-page repro run #{KEY} f1 --on fix --head #{HEAD}", rows.first['command']
  end

  def test_a_blocking_finding_with_only_a_reproduction_is_not_told_to_write_one
    seed('f1', tag: 'blocking')
    reproduction(verdict: 'not_attempted')

    refute_equal 'write-repro', actions['f1']
  end

  def test_a_conflict_between_spec_and_reading_goes_to_a_walk
    seed('f1', reproduction_steps: STEPS)
    reproduced
    fix_check
    check

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_a_conflict_with_a_walk_at_the_head_is_done
    seed('f1', reproduction_steps: STEPS)
    reproduced
    fix_check
    fixwalk
    check(walk: 'fixed')

    assert_empty rows
  end

  def test_a_check_recorded_before_the_walk_at_the_head_is_read_again
    seed('f1', reproduction_steps: STEPS)
    reproduced
    fix_check
    fixwalk
    check

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_conflict_with_a_walk_at_another_head_still_goes_to_a_walk
    seed('f1', reproduction_steps: STEPS)
    reproduced
    fixwalk(head: SHAS[2])
    check

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_a_conflict_that_walk_decided_is_done
    seed('f1', reproduction_steps: STEPS)
    check(decided_by: %w[spec walk])

    assert_empty rows
  end

  def test_a_conflict_without_steps_is_done
    seed('f1')
    check

    assert_empty rows
  end

  def test_a_conflict_without_a_usable_review_app_is_done
    seed('f1', reproduction_steps: STEPS)
    check
    app(url: nil, sha: HEAD, reason: 'no deployment')

    assert_empty rows
  end

  def test_a_check_at_another_head_is_ignored
    seed('f1')
    check(verdict: 'fixed', decided_by: ['spec'], head: SHAS[2])

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_check_at_the_head_is_done
    seed('f1')
    check(verdict: 'looks_fixed', decided_by: ['reading'])

    assert_empty rows
  end

  def test_a_finding_without_a_behaviour_claim_is_read
    seed('f1', behavior_claim: false, tag: 'blocking')
    reproduced

    row = rows.first
    assert_equal 'read', row['action']
    assert_includes row['command'], '--reading checked_in_diff'
  end

  def test_a_missing_behaviour_claim_counts_as_behaviour
    @site.touch(KEY, 'findings/f1', { 'source' => 'claude', 'file' => 'a.rb', 'line' => 3, 'subject' => 'x', 'decision' => 'open' })
    reproduced

    assert_equal({ 'f1' => 'spec' }, actions)
  end

  def test_a_reproduced_spec_without_a_fix_check_runs_the_spec
    seed('f1', reproduction_steps: STEPS)
    reproduced

    row = rows.first
    assert_equal 'spec', row['action']
    assert_equal "review-page repro run #{KEY} f1 --on fix --head #{HEAD}", row['command']
  end

  def test_a_blocking_finding_with_no_repro_gets_one_written
    seed('f1', tag: 'blocking', reproduction_steps: STEPS)

    row = rows.first
    assert_equal 'write-repro', row['action']
    assert_equal "write a repro spec, then: review-page repro new #{KEY} f1 --spec-path <path> --spec-file <file> ; review-page repro run #{KEY} f1 --on #{SHAS[0]}", row['command']
  end

  def test_a_non_blocking_finding_with_no_repro_walks
    seed('f1', tag: 'non-blocking', reproduction_steps: STEPS)

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_any_local_record_means_no_new_repro
    seed('f1', tag: 'blocking')
    Store.write_record(@state, 'f1', { 'finding' => 'f1', 'verdict' => 'not_reproduced' })

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_repro_meta_alone_means_no_new_repro
    seed('f1', tag: 'blocking')
    FileUtils.mkdir_p(Store.item(@state, 'f1'))
    File.write(File.join(Store.item(@state, 'f1'), 'meta.json'), '{}')

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_an_old_repro_doc_is_not_read
    seed('f1', tag: 'blocking')
    without = actions
    @site.touch(KEY, 'repro/f1', { 'verdict' => 'reproduced', 'expect' => { 'subject' => 'fail' } })

    assert_equal without, actions
  end

  def test_a_not_attempted_runner_reproduction_means_no_new_repro
    seed('f1', tag: 'blocking')
    @site.touch(KEY, 'reproduction/f1-runner', { 'finding' => 'f1', 'name' => 'runner', 'title' => 'x', 'verdict' => 'not_attempted' })

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_reproduced_runner_reproduction_is_spec_capable_and_not_a_rerun
    seed('f1')
    @site.touch(KEY, 'reproduction/f1-runner', { 'finding' => 'f1', 'name' => 'runner', 'title' => 'x', 'verdict' => 'reproduced',
                                                 'runs' => [{ 'label' => 'x', 'result' => 'fail' }], 'runner' => { 'expect' => { 'subject' => 'fail' } } })

    assert_equal({ 'f1' => 'spec' }, actions)
  end

  def test_the_fix_map_of_a_runner_reproduction_decides_like_a_fix_check
    seed('f1')
    @site.touch(KEY, 'reproduction/f1-runner', { 'finding' => 'f1', 'name' => 'runner', 'title' => 'x', 'verdict' => 'reproduced', 'fix' => { HEAD => { 'result' => 'fixed' } },
                                                 'runs' => [{ 'label' => 'x', 'result' => 'fail' }], 'runner' => { 'expect' => { 'subject' => 'fail' } } })

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_decisive_fix_check_goes_to_a_reading_even_with_steps_and_an_app
    %w[fixed partly not_fixed].each do |result|
      seed('f1', reproduction_steps: STEPS)
      reproduced
      fix_check(result:)

      assert_equal({ 'f1' => 'read' }, actions, result)
    end
  end

  def test_an_undecided_fix_check_falls_through_to_a_walk
    seed('f1', reproduction_steps: STEPS)
    reproduced
    fix_check(result: 'cant_tell')

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_a_walk_names_the_review_app
    seed('f1', reproduction_steps: STEPS)

    row = rows.first
    assert_equal URL, row['url']
    assert_equal "review-page fix walk #{KEY} f1 --head #{HEAD} --result seen|not_seen --screenshot <image>...", row['command']
  end

  def test_a_walk_at_the_head_goes_to_a_reading
    seed('f1', reproduction_steps: STEPS)
    fixwalk

    row = rows.first
    assert_equal 'read', row['action']
    assert_equal "review-page fix record #{KEY} f1 --head #{HEAD} --reading looks_fixed|looks_not_fixed|cant_tell --reading-file <file>", row['command']
    refute row.key?('url')
  end

  def test_a_walk_at_another_head_does_not_count
    seed('f1', reproduction_steps: STEPS)
    fixwalk(head: SHAS[2])

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_no_steps_goes_to_a_reading
    seed('f1')

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_review_app_for_another_head_is_unusable
    seed('f1', reproduction_steps: STEPS)
    app(sha: SHAS[2])

    assert_equal({ 'f1' => 'read' }, actions)
    assert_includes plan, "review app: none (not deployed at this head)\n"
  end

  def test_no_review_app_doc_is_unusable
    @site = FakeSite.new.tap { it.put_page(KEY, @site.pages[KEY]) }
    seed('f1', reproduction_steps: STEPS)

    assert_equal({ 'f1' => 'read' }, actions)
    assert_nil JSON.parse(plan('--json'))['review_app']
  end

  def test_a_review_app_reason_is_shown
    seed('f1', reproduction_steps: STEPS)
    app(url: nil, sha: nil, reason: 'two deployments')

    assert_includes plan, 'review app: none (two deployments)'
    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_removal_repro_is_not_spec_capable
    seed('f1', tag: 'blocking', reproduction_steps: STEPS)
    reproduced('f1', mode_kind: 'removal')

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_a_removal_repro_without_steps_goes_to_a_reading
    seed('f1', tag: 'blocking')
    reproduced('f1', mode_kind: 'removal')

    assert_equal({ 'f1' => 'read' }, actions)
  end

  def test_a_repro_that_expects_the_subject_to_pass_is_not_spec_capable
    seed('f1', tag: 'blocking', reproduction_steps: STEPS)
    reproduced('f1', expect: { 'subject' => 'pass' })

    assert_equal({ 'f1' => 'walk' }, actions)
  end

  def test_dropped_praise_github_and_resolved_findings_are_skipped
    seed('f1', decision: 'dropped')
    seed('f2', label: 'praise')
    seed('f3', source: 'github')
    seed('f4')
    @site.touch(KEY, 'gh/f4', { 'resolved' => true })
    seed('f5')
    @site.touch(KEY, 'gh/f5', { 'state' => 'posted' })

    assert_equal({ 'f5' => 'read' }, actions)
  end

  def test_a_pre_existing_finding_is_skipped
    seed('f1', tag: 'pre-existing')
    seed('f2')

    assert_equal({ 'f2' => 'read' }, actions)
  end

  def test_a_done_finding_is_skipped_and_a_reopened_one_is_listed
    seed('f1', done_at: '2026-11-23T10:00:00Z')
    seed('f2', done_at: '2026-11-23T10:00:00Z', reopened_at: '2026-11-24T10:00:00Z')
    seed('f3', call: { 'verdict' => 'agree', 'at' => '2026-11-23T10:00:00Z', 'head' => HEAD })

    assert_equal({ 'f2' => 'read' }, actions)
  end

  def test_findings_come_in_natural_order
    %w[r1-f1 f10 f2 r2-f1 r1-f12 r1-f2 f1].each { seed(it) }

    assert_equal %w[f1 f2 f10 r1-f1 r1-f2 r1-f12 r2-f1], rows.map { it['id'] }
  end

  def test_the_head_defaults_to_the_pages_head
    seed('f1')

    assert_equal HEAD, JSON.parse(plan('--json'))['head']
    assert_match(/\Ahead: #{HEAD[0, 10]}  review app: #{URL}\n/, plan)
  end

  def test_an_explicit_head_prefix_is_resolved
    seed('f1', reproduction_steps: STEPS)
    reproduced
    fix_check(head: SHAS[1])
    app(sha: SHAS[1])

    out = JSON.parse(plan('--json', '--head', SHAS[1][0, 8]))
    assert_equal SHAS[1], out['head']
    assert_equal URL, out['review_app']
    assert_equal ['read'], out['findings'].map { it['action'] }
  end

  def test_an_unknown_head_is_refused
    seed('f1')

    assert_raises(GenerateReviewArtifact::Commands::Refused) { plan('--head', 'abcdef1') }
  end

  def test_json_shape
    seed('f1', file: 'b.rb', line: 9, subject: 'Boom', reproduction_steps: STEPS)

    out = JSON.parse(plan('--json'))
    assert_equal %w[findings head raised_at_head review_app], out.keys.sort
    assert_equal %w[action command file id line subject url], out['findings'].first.keys.sort
    assert_equal ['f1', 'walk', 'b.rb', 9, 'Boom', URL], out['findings'].first.values_at('id', 'action', 'file', 'line', 'subject', 'url')
  end

  def test_the_text_output_lists_each_finding_with_its_command_and_a_count
    seed('f1', file: 'b.rb', line: 9, subject: 'Boom', reproduction_steps: STEPS)
    seed('f2', behavior_claim: false)

    lines = plan.lines.map(&:chomp)
    assert_equal "head: #{HEAD[0, 10]}  review app: #{URL}", lines[0]
    assert_equal 'f1  walk  b.rb:9  Boom', lines[1]
    assert_equal "  review-page fix walk #{KEY} f1 --head #{HEAD} --result seen|not_seen --screenshot <image>...  (review app: #{URL})", lines[2]
    assert_equal 'f2  read  a.rb:3  f2', lines[3]
    assert_match(/\A  review-page fix record #{KEY} f2 /, lines[4])
    assert_equal '2 to check', lines[5]
  end

  def test_a_finding_raised_at_the_plan_head_is_left_out_and_counted
    seed('r2-f1', raised_at: HEAD)
    seed('r1-f1', raised_at: SHAS[2])

    out = JSON.parse(plan('--json'))
    assert_equal ['r1-f1'], out['findings'].map { it['id'] }
    assert_equal 1, out['raised_at_head']
    assert_equal ['1 to check', '1 raised at this head, nothing to check yet'], plan.lines.map(&:chomp).last(2)
  end

  def test_a_no_claim_finding_read_as_not_fixed_is_read_again_at_the_next_head
    seed('f1', behavior_claim: false)
    check(verdict: 'looks_not_fixed', decided_by: ['reading'], head: SHAS[2])

    assert_equal({ 'f1' => 'read' }, actions)
    assert_match(/ --reading checked_in_diff\|looks_not_fixed --reading-file /, rows.first['command'])
  end

  def test_a_head_the_page_was_not_built_at_says_to_rebuild_the_page_first
    error = assert_raises(GenerateReviewArtifact::Commands::Refused) { plan('--head', '9' * 40) }

    assert_equal "#{'9' * 40} is not one of the PR's commits on the page, which was built at #{HEAD[0, 10]}. If the PR moved since, " \
                 'a rebase-only push included, rebuild the page at its head first: review-page build --findings <the findings.json the page was built from> ' \
                 "--previous #{@state.dir}/build/review-data.json, then review-page publish --key #{KEY} --replace --no-sync", error.message
  end

  def test_an_empty_plan_says_so
    assert_equal "0 to check\n", plan.lines.last
  end

  def test_plan_exits_zero
    seed('f1')
    code = nil
    capture_io { code = Fix.run(['plan', KEY], site: @site) }

    assert_equal 0, code
  end

  def test_plan_needs_exactly_the_key
    assert_raises(GenerateReviewArtifact::ReproUsage) { Fix.run(['plan'], site: @site) }
    assert_raises(GenerateReviewArtifact::ReproUsage) { Fix.run(['plan', KEY, 'f1'], site: @site) }
  end
end
