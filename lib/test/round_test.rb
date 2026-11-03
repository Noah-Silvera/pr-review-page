require 'minitest/autorun'
require 'tmpdir'
require 'json'
require_relative '../commands'
require_relative 'fake_site'

class RoundTest < Minitest::Test
  KEY = 'acme/shop/7'.freeze
  REVIEW = { 'pr' => { 'number' => 7, 'repo' => 'acme/shop', 'title' => 'Add shop', 'head_sha' => 'h1' }, 'commits' => [], 'blobs' => {} }.freeze
  Commands = GenerateReviewArtifact::Commands

  def verdict(**overrides)
    { 'thread' => 't1', 'verdict' => 'addressed', 'evidence' => 'fixed in a1', 'draft_reply' => 'Thanks', 'specs' => 'red→green' }.merge(overrides.transform_keys(&:to_s))
  end

  def finding(**overrides)
    { 'id' => 'r2-f1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'commit' => 'c9', 'file' => 'a.rb',
      'subject' => 'nil deref', 'discussion' => 'it breaks', 'line' => 3 }.merge(overrides.transform_keys(&:to_s))
  end

  def site
    FakeSite.new.tap { it.put_page(KEY, {}) }
  end

  def run_round(site, verdicts: [verdict], findings: nil, stack: 'up', terms: [], summary: 'sum', review: REVIEW)
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'build'))
      File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(review))
      out, = capture_io do
        Commands.round(site, dir, number: 2, stack:, assess: { 'verdicts' => verdicts, 'summary' => summary },
                                  findings: findings && { 'findings' => findings }, terms:, clock: -> { 'now' })
      end
      return out
    end
  end

  def written_paths(site) = site.writes.flatten.map { "#{it['collection']}/#{it['id']}" }

  def test_unknown_verdict_is_refused_naming_it
    error = assert_raises(Commands::Refused) { run_round(site, verdicts: [verdict(verdict: 'meh')]) }

    assert_match(/"meh"/, error.message)
  end

  def test_unknown_specs_value_is_refused
    assert_raises(Commands::Refused) { run_round(site, verdicts: [verdict(specs: 'green')]) }
  end

  def test_finding_ids_must_be_round_scoped
    error = assert_raises(Commands::Refused) { run_round(site, findings: [finding(id: 'f1')]) }

    assert_match(/r2-f<k>/, error.message)
  end

  def test_finding_without_line_text_takes_it_from_the_head_file
    s = site
    review = REVIEW.merge('head' => { 'files' => [{ 'path' => 'a.rb', 'blob' => 'b1' }] }, 'blobs' => { 'b1' => "one\ntwo\nthree\n" })
    run_round(s, findings: [finding, finding(id: 'r2-f2', line_text: 'given')], review:)

    assert_equal %w[three given], %w[r2-f1 r2-f2].map { s.doc(KEY, 'findings', it)['data']['line_text'] }
  end

  def test_static_round_rewrites_specs
    s = site
    run_round(s, stack: 'static', verdicts: [verdict, verdict(thread: 't2', specs: 'n/a'), verdict(thread: 't3', specs: 'not run')])

    assert_equal ['not run', 'n/a', 'not run'], (1..3).map { s.doc(KEY, 'assess', "r2-#{it}")['data']['specs'] }
  end

  def test_up_round_keeps_specs
    s = site
    run_round(s)

    assert_equal 'red→green', s.doc(KEY, 'assess', 'r2-1')['data']['specs']
  end

  def test_leak_is_refused_and_nothing_is_written
    s = site
    assert_raises(Commands::Refused) { run_round(s, terms: ['secret-box'], verdicts: [verdict(evidence: 'ran on secret-box')]) }
    assert_raises(Commands::Refused) { run_round(s, terms: ['secret-box'], summary: 'secret-box') }
    assert_raises(Commands::Refused) { run_round(s, terms: ['secret-box'], findings: [finding(discussion: 'secret-box')]) }
    assert_empty s.writes
  end

  def test_pr_own_text_is_allowed
    s = site
    review = REVIEW.merge('pr' => REVIEW['pr'].merge('title' => 'About secret-box'))
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'build'))
      File.write(File.join(dir, 'build', 'review-data.json'), JSON.generate(review))
      capture_io { Commands.round(s, dir, number: 2, stack: 'up', assess: { 'verdicts' => [verdict(evidence: 'secret-box')], 'summary' => '' }, terms: ['secret-box']) }
    end

    assert s.doc(KEY, 'round', '2')
  end

  def test_round_doc_is_written_last
    s = site
    run_round(s, verdicts: [verdict, verdict(thread: 't2')], findings: [finding])

    assert_equal %w[assess/r2-1 assess/r2-2 findings/r2-f1 round/2], written_paths(s)
  end

  def test_new_findings_are_open_claude_findings_of_the_round
    s = site
    run_round(s, findings: [finding])
    data = s.doc(KEY, 'findings', 'r2-f1')['data']

    assert_equal [2, 'open', 'claude'], data.values_at('round', 'decision', 'source')
    assert_match(/nil deref/, data['body'])
  end

  def test_retry_after_partial_failure_skips_existing_and_writes_round
    s = site
    s.touch(KEY, 'assess/r2-1', { 'old' => true })
    out = run_round(s, verdicts: [verdict, verdict(thread: 't2')], findings: [finding])

    assert_equal({ 'old' => true }, s.doc(KEY, 'assess', 'r2-1')['data'])
    assert s.doc(KEY, 'assess', 'r2-2')
    assert s.doc(KEY, 'round', '2')
    assert_match(/\Around 2:/, out)
  end

  def test_existing_round_writes_nothing
    s = site
    s.touch(KEY, 'round/2', { 'round' => 2 })
    out = run_round(s)

    assert_equal "round 2 already recorded\n", out
    assert_empty s.writes
  end

  def test_counts
    s = site
    verdicts = ['addressed', 'addressed', 'partly', 'pushed back: sound', 'pushed back: unsound', 'asks you a question', 'untouched', "outdated, can't tell"]
    out = run_round(s, verdicts: verdicts.each_with_index.map { |v, i| verdict(thread: "t#{i}", verdict: v) }, findings: [finding])

    assert_equal({ 'addressed' => 2, 'partly' => 1, 'pushed_back' => 2, 'question' => 1, 'untouched' => 1, 'outdated' => 1, 'new_findings' => 1 },
                 s.doc(KEY, 'round', '2')['data']['counts'])
    assert_match(%r{\Around 2: 2 addressed.* \(up\)\nhttps://pages.fake/r/acme/shop/7/\n\z}m, out)
  end

  def test_static_reason_per_stack
    reasons = %w[up static static_after_wait].to_h do |stack|
      s = site
      run_round(s, stack:)
      [stack, s.doc(KEY, 'round', '2')['data'].values_at('static', 'static_reason')]
    end

    assert_equal({ 'up' => [false, nil], 'static' => [true, 'replies only, no new code'],
                   'static_after_wait' => [true, 'the stack was busy for over an hour'] }, reasons)
  end
end
