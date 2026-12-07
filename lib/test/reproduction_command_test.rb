require_relative 'repro_fixture'
require_relative '../reproduction_command'
require_relative '../review_show'

class ReproductionCommandTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Command = GenerateReviewArtifact::ReproductionCommand
  Show = GenerateReviewArtifact::ReviewShow
  HEAD = 'abcdef1234567890'.freeze
  BASE = '1234567abcdef000'.freeze

  def setup
    setup_repro
    @site = FakeSite.new
    data = { 'pr' => { 'title' => 'Charge once' }, 'commits' => [{ 'sha' => BASE, 'message' => 'Start' }], 'head' => { 'sha' => HEAD }, 'blobs' => {} }
    @site.put_page(KEY, { 'index.html' => '<html></html>', 'review-data.json' => JSON.generate(data) })
    @site.touch(KEY, 'review/meta', { 'pr' => { 'repo' => 'acme/shop', 'number' => 7, 'title' => 'Charge once', 'head_sha' => HEAD, 'head_ref' => 'topic', 'base' => 'main', 'merge_base' => BASE, 'plugin' => 'x' },
                                      'commits' => [{ 'sha' => BASE, 'title' => 'Start', 'verdict' => nil }] })
    @site.touch(KEY, 'findings/f1', { 'source' => 'claude', 'file' => 'a.rb', 'line' => 3, 'subject' => 'Charges twice', 'behavior_claim' => true, 'decision' => 'open', 'body' => 'x' })
  end

  def teardown = teardown_repro

  def entry(**extra)
    { 'name' => 'script', 'title' => 'Checkout script', 'verdict' => 'reproduced', 'command' => './charge.sh',
      'runs' => [{ 'label' => 'head', 'commit' => HEAD, 'expected' => 'pass', 'result' => 'fail' }] }.merge(extra.transform_keys(&:to_s))
  end

  def put(data, terms: [])
    file = File.join(@tmp, 'reproduction.json')
    File.write(file, JSON.generate(data))
    capture_io { Command.run(['put', KEY, 'f1', '--file', file], site: @site, terms:, clock: -> { 't1' }) }.first
  end

  def fix(*args) = capture_io { Command.run(['fix', KEY, 'f1', *args], site: @site, clock: -> { 't2' }) }.first

  def record(name = 'script') = @site.doc(KEY, 'reproduction', "f1-#{name}")&.fetch('data')

  def test_put_writes_the_reproduction_and_its_screenshots_relative_to_the_file
    File.binwrite(File.join(@tmp, 'seen.png'), 'png')
    printed = put(entry(runs: [{ 'label' => 'app', 'url' => 'https://pr-7.example.com/', 'result' => 'fail', 'screenshots' => ['seen.png'] }]))

    assert_equal "f1: reproduction script reproduced (1 screenshots)\n", printed
    assert_equal %w[f1 reproduced t1], record.values_at('finding', 'verdict', 'at')
    assert_equal ['f1-script-1-1'], record['runs'][0]['screenshots']
    assert_equal "data:image/png;base64,#{['png'].pack('m0')}", @site.doc(KEY, 'walk', 'f1-script-1-1')['data']['data_url']
  end

  def test_put_again_replaces_the_record_and_removes_its_old_screenshots
    File.binwrite(File.join(@tmp, 'seen.png'), 'png')
    put(entry(runs: [{ 'label' => 'app', 'result' => 'fail', 'screenshots' => ['seen.png', 'seen.png'] }]))
    put(entry(verdict: 'not_reproduced', runs: [{ 'label' => 'app', 'result' => 'pass', 'screenshots' => ['seen.png'] }]))

    assert_equal 'not_reproduced', record['verdict']
    assert @site.doc(KEY, 'walk', 'f1-script-1-1')
    assert_nil @site.doc(KEY, 'walk', 'f1-script-1-2')
  end

  def test_put_refuses_a_bad_record_an_unknown_finding_and_a_local_term
    assert_includes assert_raises(Refused) { put(entry(verdict: 'maybe')) }.message, 'verdict "maybe" not in'
    assert_includes assert_raises(Refused) { put(entry(runs: [{ 'label' => 'head', 'result' => 'fail', 'note' => 'on secret-box' }]), terms: ['secret-box']) }.message, 'secret-box'
    file = File.join(@tmp, 'other.json')
    File.write(file, JSON.generate(entry))
    assert_includes assert_raises(Refused) { capture_io { Command.run(['put', KEY, 'f9', '--file', file], site: @site, terms: []) } }.message, 'no such finding f9'
    assert_nil record
  end

  def test_fix_records_a_result_per_head_on_the_one_reproduction
    put(entry)
    assert_equal "f1: reproduction script fixed at abcdef1234\n", fix('--head', 'abcdef1', '--result', 'fixed', '--note', 'passes now')

    assert_equal({ HEAD => { 'result' => 'fixed', 'at' => 't2', 'note' => 'passes now' } }, record['fix'])
  end

  def test_fix_needs_a_name_when_the_finding_has_several_reproductions
    put(entry)
    put(entry(name: 'app', title: 'App walk'))

    assert_includes assert_raises(Refused) { fix('--head', HEAD, '--result', 'fixed') }.message, '--name app|script'
    fix('--head', HEAD, '--result', 'not_fixed', '--name', 'app')
    assert_equal 'not_fixed', record('app')['fix'][HEAD]['result']
    assert_nil record['fix']
  end

  def test_fix_refuses_an_unknown_result_a_head_outside_the_pr_and_no_reproduction
    assert_includes assert_raises(Refused) { fix('--head', HEAD, '--result', 'fixed') }.message, 'has no reproduction'
    put(entry)
    assert_includes assert_raises(GenerateReviewArtifact::ReproUsage) { fix('--head', HEAD, '--result', 'great') }.message, 'not in fixed|partly'
    assert_includes assert_raises(Refused) { fix('--head', 'ffffffff', '--result', 'fixed') }.message, "is not one of the PR's commits"
  end

  def test_review_show_gives_the_head_base_commits_findings_with_their_reproductions_and_no_checkout
    put(entry)
    shown = JSON.parse(capture_io { Show.run(['show', KEY, '--json'], site: @site) }.first)

    assert_equal [HEAD, 'main', BASE], shown['pr'].values_at('head_sha', 'base', 'merge_base')
    refute_includes shown['pr'], 'plugin'
    assert_equal [{ 'sha' => BASE, 'title' => 'Start' }], shown['commits']
    assert_equal [{ 'name' => 'script', 'title' => 'Checkout script', 'verdict' => 'reproduced' }], shown['findings'][0]['reproductions']
    assert_equal ['f1', 'a.rb', 3], shown['findings'][0].values_at('id', 'file', 'line')
    assert_nil shown['checkout']
  end
end
