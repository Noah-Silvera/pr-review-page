require_relative 'repro_fixture'
require_relative '../fix_command'

class FixCommandTest < Minitest::Test
  Refused = GenerateReviewArtifact::Commands::Refused
  Usage = GenerateReviewArtifact::ReproUsage
  Fix = GenerateReviewArtifact::FixCommand
  KEY = 'acme/shop/7'.freeze
  SHAS = %w[1 2 3 4].map { it * 40 }.freeze
  HEAD = SHAS[3]
  STEPS = '1. Open the cart'.freeze

  def setup
    @site = FakeSite.new
    data = { 'commits' => SHAS.first(3).map { { 'sha' => it } }, 'head' => { 'sha' => HEAD } }
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) })
    @dir = Dir.mktmpdir
    @saved_state_home = ENV.fetch('XDG_STATE_HOME', nil)
    ENV['XDG_STATE_HOME'] = File.join(@dir, 'state')
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS)
  end

  def teardown
    @saved_state_home ? ENV['XDG_STATE_HOME'] = @saved_state_home : ENV.delete('XDG_STATE_HOME')
    FileUtils.remove_entry(@dir)
  end

  def seed(id, **data)
    @site.touch(KEY, "findings/#{id}", { 'source' => 'claude', 'file' => 'a.rb', 'line' => 3, 'subject' => id, 'decision' => 'open' }.merge(data.transform_keys(&:to_s)))
  end

  def image(name = "s#{Dir.children(@dir).size}.jpg")
    File.join(@dir, name).tap { File.binwrite(it, 'jpegbytes') }
  end

  def fix(*args) = capture_io { Fix.run(args, site: @site) }.first

  def walk(id = 'f1', head: HEAD, result: 'seen', shots: 1)
    fix('walk', KEY, id, '--head', head, '--result', result, *Array.new(shots) { ['--screenshot', image] }.flatten)
  end

  def finding(id = 'f1') = @site.doc(KEY, 'findings', id)['data']

  def fixwalk(id = 'f1') = @site.doc(KEY, 'fixwalk', id)&.fetch('data')

  def walk_ids = @site.docs(KEY, 'walk').map { it['id'] }.sort

  def test_a_walk_writes_the_fix_walk_and_one_doc_per_screenshot_in_one_batch
    out = walk(shots: 2)

    assert_equal "f1: fix walk at #{HEAD[0, 10]}: not_fixed (2 screenshots)\n", out
    assert_equal 1, @site.writes.size
    assert_equal %w[f1_444444444444-1 f1_444444444444-2], walk_ids
    assert_equal ['f1', 1, HEAD], @site.doc(KEY, 'walk', 'f1_444444444444-1')['data'].values_at('finding', 'n', 'head')
    assert_match(%r{\Adata:image/jpeg;base64,}, @site.doc(KEY, 'walk', 'f1_444444444444-2')['data']['data_url'])
    assert_equal %w[walk/f1_444444444444-1 walk/f1_444444444444-2], fixwalk['screenshots']
    assert_equal [HEAD, 'seen', 'not_fixed', nil], fixwalk.values_at('head', 'result', 'status', 'was')
    assert_equal 'f1', fixwalk['finding']
    assert_match(/\A\d{4}-\d\d-\d\dT/, fixwalk['at'])
  end

  def test_not_seen_is_fixed
    assert_includes walk(result: 'not_seen'), ': fixed (1 screenshots)'
    assert_equal ['not_seen', 'fixed'], fixwalk.values_at('result', 'status')
  end

  def test_a_posted_finding_can_be_walked
    @site.touch(KEY, 'gh/f1', { 'state' => 'posted' })
    walk

    assert_equal 'not_fixed', fixwalk['status']
  end

  def test_a_finalized_finding_can_be_walked
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, finalized: true)
    walk

    assert_equal 'not_fixed', fixwalk['status']
  end

  def test_a_rewritten_away_commit_on_the_page_is_accepted
    walk(head: SHAS[0][0, 7])

    assert_equal SHAS[0], fixwalk['head']
    assert_equal %w[f1_111111111111-1], walk_ids
  end

  def test_the_page_head_is_accepted_by_prefix
    walk(head: HEAD[0, 10])

    assert_equal HEAD, fixwalk['head']
  end

  def test_a_head_not_in_the_pr_is_refused
    assert_raises(Refused) { walk(head: '9' * 40) }
    assert_nil fixwalk
    assert_empty @site.writes
  end

  def test_a_prefix_under_seven_characters_is_refused
    assert_raises(Refused) { walk(head: HEAD[0, 6]) }
    assert_nil fixwalk
  end

  def test_an_ambiguous_prefix_is_refused
    @site.put_page(KEY, { 'review-data.json' => JSON.generate('commits' => [{ 'sha' => "abcdef1#{'0' * 33}" }, { 'sha' => "abcdef1#{'1' * 33}" }]) }, replace: true)

    error = assert_raises(Refused) { walk(head: 'abcdef1') }
    assert_includes error.message, 'more than one'
  end

  def test_a_dropped_finding_is_refused
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, decision: 'dropped')

    assert_raises(Refused) { walk }
    assert_nil fixwalk
  end

  def test_a_done_finding_is_refused_on_walk
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, done_at: '2026-11-23T10:00:00Z')

    error = assert_raises(Refused) { walk }
    assert_equal 'f1 is done on the page; Reopen it there first', error.message
    assert_nil fixwalk
  end

  def test_a_reopened_finding_is_walked
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, done_at: '2026-11-23T10:00:00Z', reopened_at: '2026-11-24T10:00:00Z')
    walk

    refute_nil fixwalk
  end

  def test_a_github_comment_is_refused
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, source: 'github')

    assert_raises(Refused) { walk }
    assert_nil fixwalk
  end

  def test_a_finding_without_steps_is_refused
    seed('f2', commit: SHAS[0])

    assert_raises(Refused) { walk('f2') }
    assert_nil fixwalk('f2')
  end

  def test_an_unknown_finding_is_refused
    assert_raises(Refused) { walk('nope') }
  end

  def test_was_is_the_reproduction_walks_head_when_it_saw_the_bug
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, steps_walk: { 'result' => 'seen', 'head' => SHAS[1], 'screenshots' => ['walk/f1-1'] })
    walk(result: 'not_seen')

    assert_equal SHAS[1], fixwalk['was']
  end

  def test_was_is_nil_when_the_reproduction_walk_did_not_see_the_bug
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, steps_walk: { 'result' => 'not_seen', 'head' => SHAS[1], 'screenshots' => ['walk/f1-1'] })
    walk

    assert_nil fixwalk['was']
  end

  def test_was_is_the_walk_reproductions_head_when_it_reproduced_the_bug
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, steps_walk: { 'result' => 'seen', 'head' => SHAS[0], 'screenshots' => [] })
    @site.touch(KEY, 'reproduction/f1-walk', { 'finding' => 'f1', 'name' => 'walk', 'verdict' => 'reproduced', 'head' => SHAS[2] })
    walk(result: 'not_seen')

    assert_equal SHAS[2], fixwalk['was']

    @site.touch(KEY, 'reproduction/f1-walk', { 'finding' => 'f1', 'name' => 'walk', 'verdict' => 'not_reproduced', 'head' => SHAS[2] })
    walk(result: 'not_seen')

    assert_nil fixwalk['was']
  end

  def test_a_second_walk_at_the_same_head_with_fewer_screenshots_removes_the_extras
    walk(shots: 3)
    walk(result: 'not_seen', shots: 1)

    assert_equal %w[f1_444444444444-1], walk_ids
    assert_equal %w[walk/f1_444444444444-1], fixwalk['screenshots']
    assert_equal 'fixed', fixwalk['status']
  end

  def test_a_walk_at_a_new_head_removes_the_previous_heads_screenshots
    walk(shots: 2)
    walk(head: SHAS[2], shots: 1)

    assert_equal %w[f1_333333333333-1], walk_ids
    assert_equal SHAS[2], fixwalk['head']
  end

  def test_the_finding_and_its_reproduction_walk_are_untouched
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS, steps_walk: { 'result' => 'seen', 'head' => SHAS[1], 'screenshots' => ['walk/f1-1'] })
    @site.touch(KEY, 'walk/f1-1', { 'finding' => 'f1', 'n' => 1, 'data_url' => 'data:image/png;base64,AA' })
    before = [finding, @site.doc(KEY, 'findings', 'f1')['version'], @site.doc(KEY, 'walk', 'f1-1')]
    walk(shots: 2)
    walk(result: 'not_seen')

    assert_equal before, [finding, @site.doc(KEY, 'findings', 'f1')['version'], @site.doc(KEY, 'walk', 'f1-1')]
    assert_includes walk_ids, 'f1-1'
  end

  def test_a_version_conflict_is_retried
    walk
    @site.before_write = -> { @site.touch(KEY, 'fixwalk/f1', @site.doc(KEY, 'fixwalk', 'f1')['data']) }
    walk(result: 'not_seen')

    assert_equal 'fixed', fixwalk['status']
    assert_equal 3, @site.writes.size
  end

  def test_an_unknown_or_missing_verb_is_a_usage_error
    assert_raises(Usage) { fix('frobnicate') }
    assert_raises(Usage) { fix }
  end

  def test_missing_options_are_usage_errors
    assert_raises(Usage) { fix('walk', KEY, 'f1', '--head', HEAD, '--result', 'seen') }
    assert_raises(Usage) { fix('walk', KEY, 'f1', '--result', 'seen', '--screenshot', image) }
    assert_raises(Usage) { fix('walk', KEY, 'f1', '--head', HEAD, '--screenshot', image) }
    assert_raises(Usage) { fix('walk', KEY, 'f1', '--head', HEAD, '--result', 'maybe', '--screenshot', image) }
  end

  def test_a_bad_image_is_refused
    path = File.join(@dir, 'a.gif').tap { File.binwrite(it, 'x') }

    assert_raises(Refused) { fix('walk', KEY, 'f1', '--head', HEAD, '--result', 'seen', '--screenshot', path) }
    assert_empty @site.writes
  end

  def stub_linker = ->(text, at:, file:) { "#{text} [linked at #{at[0, 7]} in #{file}]" }

  def record(id = 'f1', reading: 'looks_fixed', head: HEAD, text: 'The guard is now in place.', linker: stub_linker)
    path = File.join(@dir, 'reading.md').tap { File.write(it, text) }
    capture_io { Fix.run(['record', KEY, id, '--head', head, '--reading', reading, '--reading-file', path], site: @site, linker:) }.first
  end

  def check(id = 'f1') = @site.doc(KEY, 'check', id)&.fetch('data')

  def seed_behaviour(claim = true, **data) = seed('f1', commit: SHAS[0], reproduction_steps: STEPS, behavior_claim: claim, **data)

  def spec_check(head: HEAD, result: 'fixed', **extra)
    state = GenerateReviewArtifact::State.new(KEY)
    fix = GenerateReviewArtifact::ReproStore.load_fix(state, 'f1') || { 'was' => { 'sha' => SHAS[0], 'spec_digest' => 'abc', 'run' => {} }, 'checks' => {} }
    fix['checks'][head] = { 'run' => {}, 'result' => result, 'examples' => [{ 'name' => 'ex', 'was' => 'fail', 'now' => 'pass' }], 'at' => '2026-11-24T00:00:00Z' }.merge(extra)
    GenerateReviewArtifact::ReproStore.write_fix(state, 'f1', fix)
  end

  def test_a_record_with_a_spec_at_the_head_is_decided_by_the_spec
    seed_behaviour
    spec_check

    out = record(reading: 'looks_fixed')

    assert_equal "f1: fixed at #{HEAD[0, 10]} (decided by spec)\n", out
    assert_equal ['f1', HEAD, 'fixed', ['spec']], check.values_at('finding', 'head', 'verdict', 'decided_by')
    assert_match(/\A\d{4}-\d\d-\d\dT/, check['at'])
    assert_equal({ 'status' => 'fixed', 'was' => SHAS[0], 'examples' => [{ 'name' => 'ex', 'was' => 'fail', 'now' => 'pass' }] }, check['rungs']['spec'])
    assert_equal({ 'status' => 'not_needed' }, check['rungs']['walk'])
  end

  def test_a_record_without_a_spec_check_is_decided_by_the_reproductions_fixed_at_the_head
    seed_behaviour
    @site.touch(KEY, 'reproduction/f1-script', { 'finding' => 'f1', 'name' => 'script', 'verdict' => 'reproduced', 'fix' => { HEAD => { 'result' => 'fixed' } } })
    @site.touch(KEY, 'reproduction/f1-app', { 'finding' => 'f1', 'name' => 'app', 'verdict' => 'reproduced', 'fix' => { HEAD => { 'result' => 'not_fixed' }, SHAS[0] => { 'result' => 'fixed' } } })
    @site.touch(KEY, 'reproduction/f2-app', { 'finding' => 'f2', 'name' => 'app', 'verdict' => 'reproduced', 'fix' => { HEAD => { 'result' => 'fixed' } } })

    assert_equal "f1: partly at #{HEAD[0, 10]} (decided by spec)\n", record(reading: 'looks_fixed')
    assert_equal({ 'status' => 'partly', 'reproductions' => { 'script' => 'fixed', 'app' => 'not_fixed' } }, check['rungs']['spec'])
  end

  def test_a_spec_check_wins_over_the_reproductions
    seed_behaviour
    spec_check(result: 'not_fixed')
    @site.touch(KEY, 'reproduction/f1-script', { 'finding' => 'f1', 'name' => 'script', 'verdict' => 'reproduced', 'fix' => { HEAD => { 'result' => 'fixed' } } })

    record(reading: 'looks_not_fixed')
    assert_equal 'not_fixed', check['rungs']['spec']['status']
  end

  def test_a_finding_from_before_behaviour_claims_takes_either_reading
    seed_behaviour(nil)
    spec_check

    assert_equal "f1: fixed at #{HEAD[0, 10]} (decided by spec)\n", record(reading: 'looks_fixed')
    assert_equal "f1: checked_in_diff at #{HEAD[0, 10]} (decided by reading)\n", record(reading: 'checked_in_diff')
  end

  def test_a_cant_tell_spec_keeps_its_reason
    seed_behaviour
    spec_check(result: 'cant_tell', reason: 'the run errored at the head')
    record

    assert_equal 'the run errored at the head', check['rungs']['spec']['reason']
    assert_equal 'cant_tell', check['rungs']['spec']['status']
  end

  def test_a_spec_check_at_another_head_is_none_and_the_walk_at_the_head_decides
    seed_behaviour
    spec_check(head: SHAS[2])
    walk(result: 'not_seen')

    out = record

    assert_equal "f1: fixed at #{HEAD[0, 10]} (decided by walk)\n", out
    assert_equal({ 'status' => 'none' }, check['rungs']['spec'])
    assert_equal ['fixed', 'walk/f1_444444444444-1'], [check['rungs']['walk']['status'], *check['rungs']['walk']['screenshots']]
  end

  def test_a_walk_at_another_head_is_none
    seed_behaviour
    walk(head: SHAS[2])

    out = record

    assert_equal "f1: looks_fixed at #{HEAD[0, 10]} (decided by reading)\n", out
    assert_equal({ 'status' => 'none' }, check['rungs']['walk'])
  end

  def test_a_spec_and_a_walk_that_disagree_are_a_conflict
    seed_behaviour
    spec_check
    walk

    out = record

    assert_equal "f1: conflict at #{HEAD[0, 10]} (decided by spec + walk)\n", out
    assert_equal 'not_fixed', check['rungs']['walk']['status']
  end

  def test_a_reading_against_the_spec_is_a_conflict
    seed_behaviour
    spec_check

    assert_includes record(reading: 'looks_not_fixed'), '(decided by spec + reading)'
    assert_equal 'conflict', check['verdict']
  end

  def test_nothing_decisive_and_an_unsure_reading_is_decided_by_nothing
    seed_behaviour

    assert_equal "f1: cant_tell at #{HEAD[0, 10]} (decided by nothing)\n", record(reading: 'cant_tell')
    assert_equal [], check['decided_by']
  end

  def test_a_finding_without_a_behaviour_claim_is_checked_in_the_diff
    seed_behaviour(false)
    spec_check

    assert_equal "f1: checked_in_diff at #{HEAD[0, 10]} (decided by reading)\n", record(reading: 'checked_in_diff')
    assert_equal ['checked_in_diff', ['reading']], check.values_at('verdict', 'decided_by')
  end

  def test_a_finding_without_a_behaviour_claim_can_be_recorded_looks_not_fixed_with_its_reason
    seed_behaviour(false)

    assert_equal "f1: looks_not_fixed at #{HEAD[0, 10]} (decided by reading)\n", record(reading: 'looks_not_fixed', text: 'The helper is still named x.')
    assert_equal ['looks_not_fixed', ['reading']], check.values_at('verdict', 'decided_by')
    assert_equal 'looks_not_fixed', check['rungs']['reading']['status']
  end

  def test_looks_not_fixed_without_a_reason_is_refused
    seed_behaviour(false)

    assert_raises(Refused) { record(reading: 'looks_not_fixed', text: " \n") }
    assert_nil check
  end

  def test_the_reading_text_is_stored_through_the_linker
    seed_behaviour

    record(text: "Fixed in `a.rb:3`.\n")

    assert_equal({ 'status' => 'looks_fixed', 'text' => "Fixed in `a.rb:3`. [linked at 4444444 in a.rb]" }, check['rungs']['reading'])
  end

  def test_a_posted_finding_can_be_recorded
    seed_behaviour
    @site.touch(KEY, 'gh/f1', { 'state' => 'posted' })
    record

    assert_equal 'looks_fixed', check['verdict']
  end

  def test_a_second_record_replaces_the_check
    seed_behaviour
    record
    record(reading: 'looks_not_fixed', head: SHAS[2])

    assert_equal ['looks_not_fixed', SHAS[2]], check.values_at('verdict', 'head')
    assert_equal 1, @site.docs(KEY, 'check').size
  end

  def test_a_version_conflict_is_retried
    seed_behaviour
    record
    @site.before_write = -> { @site.touch(KEY, 'check/f1', check) }
    record(reading: 'cant_tell')

    assert_equal 'cant_tell', check['verdict']
    assert_equal 3, @site.writes.size
  end

  def test_a_record_never_touches_the_finding_or_the_repro_record
    seed_behaviour
    spec_check
    before = [finding, @site.doc(KEY, 'findings', 'f1')['version'], File.read(GenerateReviewArtifact::ReproStore.fix_path(GenerateReviewArtifact::State.new(KEY), 'f1'))]
    record

    assert_equal before, [finding, @site.doc(KEY, 'findings', 'f1')['version'], File.read(GenerateReviewArtifact::ReproStore.fix_path(GenerateReviewArtifact::State.new(KEY), 'f1'))]
  end

  def test_record_refuses_a_dropped_finding_a_github_comment_and_an_unknown_finding
    seed_behaviour(decision: 'dropped')
    assert_raises(Refused) { record }
    seed_behaviour(source: 'github')
    assert_raises(Refused) { record }
    assert_raises(Refused) { record('nope') }
    assert_nil check
    assert_empty @site.writes
  end

  def test_record_refuses_a_done_finding
    seed_behaviour(done_at: '2026-11-23T10:00:00Z')

    error = assert_raises(Refused) { record }
    assert_equal 'f1 is done on the page; Reopen it there first', error.message
    assert_nil check
  end

  def test_record_refuses_a_finding_resolved_on_github
    seed_behaviour
    @site.touch(KEY, 'gh/f1', { 'state' => 'posted', 'resolved' => true })

    error = assert_raises(Refused) { record }
    assert_equal 'f1 is done on the page; Reopen it there first', error.message
    assert_nil check
  end

  def test_record_refuses_a_head_that_is_not_in_the_pr
    seed_behaviour

    assert_raises(Refused) { record(head: '9' * 40) }
    assert_nil check
  end

  def test_record_refuses_a_reading_that_does_not_match_the_behaviour_claim
    seed_behaviour(true)
    error = assert_raises(Refused) { record(reading: 'checked_in_diff') }
    assert_includes error.message, 'looks_fixed'
    seed_behaviour(false)
    %w[looks_fixed cant_tell].each { |reading| assert_includes assert_raises(Refused) { record(reading:) }.message, 'checked_in_diff' }
    assert_nil check
  end

  def test_an_unknown_reading_is_a_usage_error
    seed_behaviour

    assert_raises(Usage) { record(reading: 'fixed') }
    assert_nil check
  end

  def test_missing_record_options_are_usage_errors
    assert_raises(Usage) { capture_io { Fix.run(['record', KEY, 'f1', '--head', HEAD], site: @site) } }
    assert_raises(Usage) { capture_io { Fix.run(['record', KEY, 'f1', '--reading', 'looks_fixed', '--reading-file', 'x'], site: @site) } }
  end

  def test_an_empty_or_missing_reading_file_is_refused
    seed_behaviour
    assert_raises(Refused) { record(text: " \n") }
    args = ['record', KEY, 'f1', '--head', HEAD, '--reading', 'looks_fixed', '--reading-file', File.join(@dir, 'absent.md')]
    assert_raises(Refused) { capture_io { Fix.run(args, site: @site, linker: stub_linker) } }
    assert_nil check
  end
end
