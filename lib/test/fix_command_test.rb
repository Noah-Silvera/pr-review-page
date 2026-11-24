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
    seed('f1', commit: SHAS[0], reproduction_steps: STEPS)
  end

  def teardown = FileUtils.remove_entry(@dir)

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
end
