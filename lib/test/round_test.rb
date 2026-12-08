require_relative 'repro_fixture'
require_relative 'code_links_fixture'
require_relative '../round_command'

class RoundTest < Minitest::Test
  include ReproFixture

  Refused = GenerateReviewArtifact::Commands::Refused
  Usage = GenerateReviewArtifact::ReproUsage
  Round = GenerateReviewArtifact::Round
  GitHubError = GenerateReviewArtifact::GitHubError

  REVIEW = { 'pr' => { 'number' => 7, 'repo' => 'acme/shop', 'title' => 'Add shop', 'head_sha' => 'h1' }, 'commits' => [], 'blobs' => {}, 'built_at' => '2026-01-01T00:00:00Z' }.freeze

  class StubGitHub
    attr_reader :paths

    def initialize(pr: { 'state' => 'open', 'merged' => false, 'head' => { 'sha' => 'h1' }, 'user' => { 'login' => 'Author' } }, items: {}, fail: false)
      @pr = pr
      @items = items
      @fail = fail
      @paths = []
    end

    def rest(path, **)
      @paths << path
      raise GitHubError, 'gh api: boom' if @fail

      @pr
    end

    def rest_all(path)
      @paths << path
      @items.fetch(path.sub(%r{/\d+/}, '/N/'), [])
    end
  end

  def setup
    setup_repro
    @site = FakeSite.new.tap { it.put_page(KEY, {}) }
    write_review(REVIEW)
  end

  def teardown
    ENV.delete('REVIEW_PAGE_SESSION_ID')
    teardown_repro
  end

  def write_review(review)
    FileUtils.mkdir_p(File.join(@state.dir, 'build'))
    File.write(File.join(@state.dir, 'build', 'review-data.json'), JSON.generate(review))
  end

  def verdict(**overrides)
    { 'thread' => 't1', 'verdict' => 'addressed', 'evidence' => 'fixed in a1', 'specs' => 'red→green' }.merge(overrides.transform_keys(&:to_s))
  end

  def finding(**overrides)
    { 'id' => 'r2-f1', 'label' => 'issue', 'tag' => 'blocking', 'confidence' => 'verified', 'commit' => 'c9', 'file' => 'a.rb',
      'subject' => 'nil deref', 'explanation' => 'it breaks', 'impact' => 'checkout 500s', 'behavior_claim' => true, 'reproduction_steps' => '1. check out', 'line' => 3 }.merge(overrides.transform_keys(&:to_s))
  end

  def record_round(verdicts: [verdict], findings: nil, specs: 'ran', terms: [], summary: 'sum', session: nil, number: 2, static_reason: nil, head: 'h2', replace: false, clock: -> { 'now' })
    capture_io do
      Round.record(@site, @state, number:, specs:, head:, static_reason:, session:, terms:, clock:, replace:,
                                  assess: { 'verdicts' => verdicts, 'summary' => summary }, findings: findings && { 'findings' => findings })
    end.first
  end

  def written_paths = @site.writes.flatten.map { "#{it['collection']}/#{it['id']}" }

  def round_doc(number = 2) = @site.doc(KEY, 'round', number.to_s)['data']

  def rounds_file = JSON.parse(File.read(File.join(@state.dir, 'rounds.json')))

  def repo_settings(round)
    file = File.join(ENV['XDG_CONFIG_HOME'], 'pr-review-page', 'config.json')
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, JSON.generate('repos' => { 'acme/shop' => { 'round' => round, 'repro' => { 'runner' => 'auto' } } }))
  end

  def linker_for(github_for = linking_github)
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => CodeLinksFixture.repo.dir))
    GenerateReviewArtifact::FindingsLink.linker(KEY, github_for:)
  end

  def linking_github
    repo = CodeLinksFixture.repo
    fake = Object.new
    fake.define_singleton_method(:rest) do |request|
      next { 'head' => { 'sha' => repo.head }, 'base' => { 'sha' => repo.main } } if request == 'pulls/7'
      next { 'merge_base_commit' => { 'sha' => repo.base } } unless request.start_with?('contents/')

      path, ref = request.delete_prefix('contents/').split('?ref=')
      { 'sha' => `git --git-dir #{repo.git_dir} rev-parse #{ref}:#{path}`.strip }
    end
    ->(_repo) { fake }
  end

  def test_evidence_is_linked_at_the_head
    linked = "[lib/tasks/validate.rake:2](https://github.com/acme/shop/blob/#{CodeLinksFixture.repo.main}/lib/tasks/validate.rake#L2)"
    capture_io do
      Round.record(@site, @state, number: 2, specs: 'ran', head: 'h2', terms: [], clock: -> { 'now' }, linker: linker_for,
                                  assess: { 'verdicts' => [verdict(evidence: 'see lib/tasks/validate.rake:2')], 'summary' => 'lib/tasks/validate.rake:2' })
    end
    data = @site.doc(KEY, 'assess', 'r2-1')['data']

    assert_equal "see #{linked}", data['evidence']
    assert_equal 'lib/tasks/validate.rake:2', round_doc['summary']
  end

  def test_a_round_writes_the_texts_unchanged_when_linking_raises
    broken = ->(_repo) { raise GitHubError, 'gh: boom' }
    err = capture_io do
      Round.record(@site, @state, number: 2, specs: 'ran', head: 'h2', terms: [], clock: -> { 'now' }, linker: linker_for(broken),
                                  assess: { 'verdicts' => [verdict(evidence: 'see lib/tasks/validate.rake:2')], 'summary' => 's' })
    end.last
    data = @site.doc(KEY, 'assess', 'r2-1')['data']

    assert_equal 'see lib/tasks/validate.rake:2', data['evidence']
    assert_equal ["not linked: gh: boom\n"], err.lines
    assert_equal 'ran', round_doc['specs']
  end

  def test_unknown_verdict_is_refused_naming_it
    error = assert_raises(Refused) { record_round(verdicts: [verdict(verdict: 'meh')]) }

    assert_match(/"meh"/, error.message)
  end

  def test_a_verdict_with_a_draft_reply_is_refused_naming_the_field
    error = assert_raises(Refused) { record_round(verdicts: [verdict(draft_reply: 'Thanks')]) }

    assert_match(/verdicts\[0\]\.draft_reply is no longer accepted; a round writes the verdict and evidence, and the reviewer writes the reply/, error.message)
    assert_empty @site.writes
  end

  def test_a_verdict_without_a_draft_reply_records_an_assess_doc_without_one
    record_round

    data = @site.doc(KEY, 'assess', 'r2-1')['data']
    assert_equal 'fixed in a1', data['evidence']
    refute data.key?('draft_reply')
  end

  def test_unknown_specs_value_is_refused
    assert_raises(Refused) { record_round(verdicts: [verdict(specs: 'green')]) }
  end

  def test_verdict_without_a_thread_is_refused
    assert_raises(Refused) { record_round(verdicts: [verdict(thread: ' ')]) }
  end

  def test_finding_ids_must_be_round_scoped
    error = assert_raises(Refused) { record_round(findings: [finding(id: 'f1')]) }

    assert_match(/r2-f<k>/, error.message)
  end

  def test_finding_without_line_text_takes_it_from_the_head_file
    write_review(REVIEW.merge('head' => { 'files' => [{ 'path' => 'a.rb', 'blob' => 'b1' }] }, 'blobs' => { 'b1' => "one\ntwo\nthree\n" }))
    record_round(findings: [finding, finding(id: 'r2-f2', line_text: 'given')])

    assert_equal %w[three given], %w[r2-f1 r2-f2].map { @site.doc(KEY, 'findings', it)['data']['line_text'] }
  end

  def test_a_round_does_not_bring_back_a_finding_the_reviewer_dismissed
    @site.touch(KEY, 'findings/f1', finding(id: 'f1', source: 'claude', decision: 'dropped', dropped_at: '2026-11-26T10:00:00Z', subject: 'Nil deref.'))
    record_round(findings: [finding(line_text: 'x'), finding(id: 'r2-f2', subject: 'unused argument', line_text: 'x')])

    assert_nil @site.doc(KEY, 'findings', 'r2-f1')
    assert_equal 'unused argument', @site.doc(KEY, 'findings', 'r2-f2')['data']['subject']
    assert_equal 1, round_doc['counts']['new_findings']
  end

  def test_a_round_finding_keeps_its_impact
    record_round(findings: [finding(line_text: 'x')])

    assert_equal 'checkout 500s', @site.doc(KEY, 'findings', 'r2-f1')['data']['impact']
  end

  def test_a_round_finding_keeps_its_behavior_fields_out_of_the_body
    record_round(findings: [finding(line_text: 'x')])
    data = @site.doc(KEY, 'findings', 'r2-f1')['data']

    assert_equal [true, '1. check out'], data.values_at('behavior_claim', 'reproduction_steps')
    refute_includes data['body'], 'check out'
  end

  def test_static_round_rewrites_specs
    record_round(specs: 'static', verdicts: [verdict, verdict(thread: 't2', specs: 'n/a'), verdict(thread: 't3', specs: 'not run')])

    assert_equal ['not run', 'n/a', 'not run'], (1..3).map { @site.doc(KEY, 'assess', "r2-#{it}")['data']['specs'] }
  end

  def test_unchecked_round_rewrites_specs
    record_round(specs: 'unchecked', verdicts: [verdict, verdict(thread: 't2', specs: 'n/a'), verdict(thread: 't3', specs: 'not run')])

    assert_equal ['not run', 'n/a', 'not run'], (1..3).map { @site.doc(KEY, 'assess', "r2-#{it}")['data']['specs'] }
  end

  def test_unchecked_round_stores_the_flag_and_default_reason
    record_round(specs: 'unchecked')

    assert_equal ['unchecked', false, true, 'round specs could not check them'], round_doc.values_at('specs', 'static', 'unchecked', 'static_reason')
  end

  def write_round_specs(rows, number: 2)
    dir = File.join(@state.dir, 'round-specs', number.to_s)
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'results.json'), JSON.generate(rows))
  end

  def test_ran_round_is_refused_when_round_specs_hold_an_error
    write_round_specs([{ 'path' => 'spec/a_spec.rb', 'result' => 'error' }, { 'path' => 'spec/b_spec.rb', 'result' => 'green' }])

    error = assert_raises(Refused) { record_round }

    assert_match(%r{could not check spec/a_spec\.rb for round 2: record it with --specs unchecked}, error.message)
    refute_match(/b_spec/, error.message)
    assert_empty written_paths
  end

  def test_unchecked_round_is_accepted_when_round_specs_hold_an_error
    write_round_specs([{ 'path' => 'spec/a_spec.rb', 'result' => 'error' }])
    record_round(specs: 'unchecked')

    assert_equal 'unchecked', round_doc['specs']
  end

  def test_ran_round_is_accepted_with_green_results
    write_round_specs([{ 'path' => 'spec/a_spec.rb', 'result' => 'green' }])
    record_round

    assert_equal 'ran', round_doc['specs']
  end

  def test_ran_round_keeps_specs
    record_round

    assert_equal 'red→green', @site.doc(KEY, 'assess', 'r2-1')['data']['specs']
  end

  def test_reproductions_of_new_findings_are_published_with_them
    reproduction = { 'name' => 'script', 'title' => 'Script', 'verdict' => 'reproduced', 'runs' => [{ 'label' => 'head', 'result' => 'fail' }] }
    record_round(findings: [finding('reproductions' => [reproduction])])

    assert_equal %w[r2-f1 reproduced now], @site.doc(KEY, 'reproduction', 'r2-f1-script')['data'].values_at('finding', 'verdict', 'at')
    refute_includes @site.doc(KEY, 'findings', 'r2-f1')['data'], 'reproductions'
  end

  def test_a_local_term_in_a_new_finding_reproduction_is_refused
    reproduction = { 'name' => 'script', 'title' => 'Script', 'verdict' => 'not_attempted', 'reason' => 'no secret-box access' }

    assert_raises(Refused) { record_round(terms: ['secret-box'], findings: [finding('reproductions' => [reproduction])]) }
    assert_nil @site.doc(KEY, 'reproduction', 'r2-f1-script')
  end

  def test_terms_in_verdicts_summary_or_findings_are_refused_and_nothing_is_written
    assert_raises(Refused) { record_round(terms: ['secret-box'], verdicts: [verdict(evidence: 'ran on secret-box')]) }
    assert_raises(Refused) { record_round(terms: ['secret-box'], summary: 'secret-box') }
    assert_raises(Refused) { record_round(terms: ['secret-box'], findings: [finding(explanation: 'secret-box')]) }
    assert_empty @site.writes
  end

  def test_terms_in_the_pr_own_text_are_allowed
    write_review(REVIEW.merge('pr' => REVIEW['pr'].merge('title' => 'About secret-box')))
    record_round(terms: ['secret-box'], verdicts: [verdict(evidence: 'secret-box')], summary: '')

    assert @site.doc(KEY, 'round', '2')
  end

  def test_round_doc_is_written_last
    record_round(verdicts: [verdict, verdict(thread: 't2')], findings: [finding])

    assert_equal %w[assess/r2-1 assess/r2-2 findings/r2-f1 round/2], written_paths
  end

  def test_new_findings_are_open_claude_findings_of_the_round
    record_round(findings: [finding])
    data = @site.doc(KEY, 'findings', 'r2-f1')['data']

    assert_equal [2, 'open', 'claude'], data.values_at('round', 'decision', 'source')
    assert_equal ['', nil], data.values_at('body', 'claude_body')
    assert_equal ['nil deref', 'it breaks', 'checkout 500s'], data.values_at('subject', 'explanation', 'impact')
  end

  def test_a_new_round_finding_records_the_head_it_was_raised_at
    record_round(findings: [finding], head: 'h2')

    assert_equal 'h2', @site.doc(KEY, 'findings', 'r2-f1')['data']['raised_at']
  end

  def test_a_round_finding_carries_its_root_cause_and_basis_and_reads_discussion_as_explanation
    record_round(findings: [finding(root_cause: 'stale flag', root_cause_basis: 'traced').except('explanation').merge('discussion' => 'old name')])
    data = @site.doc(KEY, 'findings', 'r2-f1')['data']

    assert_equal ['old name', 'stale flag', 'traced'], data.values_at('explanation', 'root_cause', 'root_cause_basis')
    refute data.key?('discussion')
  end

  def test_a_proven_root_cause_is_refused_in_a_round_findings_file
    assert_raises(Refused) { record_round(findings: [finding(root_cause: 'stale flag', root_cause_basis: 'proven')]) }
    assert_empty @site.writes
  end

  def test_terms_in_a_findings_impact_steps_or_root_cause_are_refused
    assert_raises(Refused) { record_round(terms: ['secret-box'], findings: [finding(impact: 'secret-box')]) }
    assert_raises(Refused) { record_round(terms: ['secret-box'], findings: [finding(reproduction_steps: 'open secret-box')]) }
    assert_raises(Refused) { record_round(terms: ['secret-box'], findings: [finding(root_cause: 'secret-box', root_cause_basis: 'traced')]) }
    assert_empty @site.writes
  end

  def test_retry_after_partial_failure_skips_existing_and_writes_round
    @site.touch(KEY, 'assess/r2-1', { 'old' => true })
    out = record_round(verdicts: [verdict, verdict(thread: 't2')], findings: [finding])

    assert_equal({ 'old' => true }, @site.doc(KEY, 'assess', 'r2-1')['data'])
    assert @site.doc(KEY, 'assess', 'r2-2')
    assert @site.doc(KEY, 'round', '2')
    assert_match(/\Around 2:/, out)
  end

  def test_existing_round_writes_nothing_to_the_site
    @site.touch(KEY, 'round/2', { 'round' => 2, 'created_at' => 'then' })
    out = record_round

    assert_equal "round 2 already recorded\n", out
    assert_empty @site.writes
  end

  def test_replace_turns_a_static_round_into_a_ran_one_and_keeps_its_findings
    record_round(specs: 'static', verdicts: [verdict, verdict(thread: 't2')], findings: [finding], session: 's1')
    out = record_round(specs: 'ran', verdicts: [verdict(thread: 't9')], head: 'h3', session: 's2', replace: true, clock: -> { 'later' })

    assert_equal ['ran', false, 'h3'], round_doc.values_at('specs', 'static', 'head')
    assert_equal 't9', @site.doc(KEY, 'assess', 'r2-1')['data']['thread']
    assert_nil @site.doc(KEY, 'assess', 'r2-2')
    assert @site.doc(KEY, 'findings', 'r2-f1')
    assert_equal [{ 'round' => 2, 'head' => 'h3', 'session' => 's2', 'at' => 'later' }], rounds_file['rounds']
    assert_match(/\Around 2:/, out)
  end

  def test_replace_turns_an_unchecked_round_into_a_ran_one
    record_round(specs: 'unchecked')
    record_round(replace: true)

    assert_equal 'ran', round_doc['specs']
  end

  def test_replace_refuses_a_round_that_already_ran
    record_round
    writes = @site.writes.size
    error = assert_raises(Refused) { record_round(replace: true) }

    assert_equal 'round 2 already ran: --replace replaces only a static or unchecked round', error.message
    assert_equal writes, @site.writes.size
  end

  def test_replace_records_only_a_ran_round
    record_round(specs: 'static')

    assert_equal '--replace records a ran round: pass --specs ran', assert_raises(Refused) { record_round(specs: 'static', replace: true) }.message
  end

  def test_record_verb_takes_replace
    record_round(specs: 'static')
    round_cli('record', KEY, '--round', '2', '--specs', 'ran', '--head', 'h2', '--assess', write_json('a.json', 'verdicts' => [verdict]), '--replace')

    assert_equal 'ran', round_doc['specs']
  end

  def test_counts
    verdicts = ['addressed', 'addressed', 'partly', 'pushed back: sound', 'pushed back: unsound', 'asks you a question', 'untouched', "outdated, can't tell"]
    out = record_round(verdicts: verdicts.each_with_index.map { |v, i| verdict(thread: "t#{i}", verdict: v) }, findings: [finding])

    assert_equal({ 'addressed' => 2, 'partly' => 1, 'pushed_back' => 2, 'question' => 1, 'untouched' => 1, 'outdated' => 1, 'new_findings' => 1 }, round_doc['counts'])
    assert_match(%r{\Around 2: 2 addressed.* \(specs ran\)\nhttps://pages.fake/r/acme/shop/7/\n\z}m, out)
  end

  def test_a_ran_round_records_how_many_specs_ran
    record_round(number: 2)
    dir = File.join(@state.dir, 'round-specs', '3')
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'results.json'), JSON.generate([{ 'path' => 'a_spec.rb', 'result' => 'red→green' }, { 'path' => 'b_spec.rb', 'result' => 'still red' }]))
    record_round(number: 3)
    record_round(number: 4, specs: 'static')

    assert_equal [0, 2, nil], [round_doc(2)['spec_count'], round_doc(3)['spec_count'], round_doc(4)['spec_count']]
    refute round_doc(4).key?('spec_count')
  end

  def test_round_doc_carries_the_head_it_checked
    record_round
    assert_equal 'h2', round_doc['head']
  end

  def test_round_doc_carries_specs_and_the_static_reason
    reasons = [['ran', nil], ['static', nil], ['static', 'replies only, no new code']].map.with_index(1) do |(specs, reason), number|
      record_round(specs:, static_reason: reason, number:)
      round_doc(number).values_at('specs', 'static', 'static_reason')
    end

    assert_equal [['ran', false, nil], ['static', true, 'no specs were run'], ['static', true, 'replies only, no new code']], reasons
  end

  def test_rounds_file_records_the_round
    record_round(session: 'S1', head: 'h2')

    assert_equal({ 'round' => 2, 'reviewed_head' => 'h2', 'claude_session_id' => 'S1', 'rounds' => [{ 'round' => 2, 'head' => 'h2', 'session' => 'S1', 'at' => 'now' }] }, rounds_file)
  end

  def test_rounds_file_appends_later_rounds_and_keeps_a_nil_session
    record_round(number: 1, head: 'h1')
    record_round(number: 2, head: 'h2')

    assert_equal [2, 'h2', nil], rounds_file.values_at('round', 'reviewed_head', 'claude_session_id')
    assert_equal [1, 2], rounds_file['rounds'].map { it['round'] }
  end

  def test_rerunning_a_recorded_round_does_not_append_twice
    record_round
    out = record_round

    assert_equal "round 2 already recorded\n", out
    assert_equal [2], rounds_file['rounds'].map { it['round'] }
  end

  def test_rerun_restores_a_missing_rounds_file_with_the_original_time
    record_round
    File.delete(File.join(@state.dir, 'rounds.json'))
    @site.touch(KEY, 'round/2', round_doc.merge('created_at' => 'first'))
    record_round

    assert_equal [{ 'round' => 2, 'head' => 'h2', 'session' => nil, 'at' => 'first' }], rounds_file['rounds']
  end

  def test_the_session_is_recorded_in_rounds_json_and_the_page_offers_no_resume
    record_round(session: 'S9')

    assert_equal 'S9', rounds_file['claude_session_id']
    refute round_doc.key?('resume')
  end

  def write_json(name, data)
    path = File.join(@tmp, name)
    File.write(path, JSON.generate(data))
    path
  end

  def round_cli(*args, github: StubGitHub.new)
    out, = capture_io { @exit = GenerateReviewArtifact::RoundCommand.run(args, site: @site, github_for: ->(_repo) { github }) }
    out
  end

  def test_record_verb_takes_the_session_from_the_environment
    ENV['REVIEW_PAGE_SESSION_ID'] = 'FROM-ENV'
    round_cli('record', KEY, '--round', '2', '--specs', 'static', '--head', 'h2', '--assess', write_json('a.json', 'verdicts' => [verdict]))

    assert_equal 0, @exit
    assert_equal 'FROM-ENV', rounds_file['claude_session_id']
  end

  def test_record_verb_prefers_the_session_option_and_reads_findings
    ENV['REVIEW_PAGE_SESSION_ID'] = 'FROM-ENV'
    round_cli('record', KEY, '--round', '2', '--specs', 'ran', '--head', 'h2', '--session', 'OPT', '--assess', write_json('a.json', 'verdicts' => [verdict]),
              '--findings', write_json('f.json', 'findings' => [finding]))

    assert_equal 'OPT', rounds_file['claude_session_id']
    assert @site.doc(KEY, 'findings', 'r2-f1')
  end

  def test_record_verb_with_a_static_reason
    round_cli('record', KEY, '--round', '2', '--specs', 'static', '--static-reason', 'docs only', '--head', 'h2', '--assess', write_json('a.json', 'verdicts' => []))

    assert_equal 'docs only', round_doc['static_reason']
  end

  def test_record_verb_usage_errors
    assess = write_json('a.json', 'verdicts' => [])

    assert_raises(Usage) { round_cli('record', KEY, '--round', '2', '--specs', 'ran', '--assess', assess) }
    assert_raises(Usage) { round_cli('record', KEY, '--round', '2', '--specs', 'up', '--head', 'h', '--assess', assess) }
    assert_raises(Usage) { round_cli('record', KEY, '--round', 'x', '--specs', 'ran', '--head', 'h', '--assess', assess) }
    assert_raises(Usage) { round_cli('record', KEY, '--round', '2', '--specs', 'ran', '--head', 'h', '--assess', File.join(@tmp, 'missing.json')) }
    assert_raises(Usage) { round_cli('bogus') }
  end

  def test_record_verb_without_a_built_review_is_refused
    FileUtils.rm_rf(File.join(@state.dir, 'build'))

    assert_raises(Refused) { round_cli('record', KEY, '--round', '1', '--specs', 'ran', '--head', 'h', '--assess', write_json('a.json', 'verdicts' => [])) }
  end

  def pr(head: 'h1', state: 'open', merged: false) = { 'state' => state, 'merged' => merged, 'head' => { 'sha' => head }, 'user' => { 'login' => 'author' } }

  def status(github, *flags)
    out = round_cli('status', KEY, *flags, github:)
    flags.include?('--json') ? JSON.parse(out) : out
  end

  def reply(path, at, login: 'Author', field: 'created_at') = { path => [{ 'user' => { 'login' => login }, field => at }] }

  def test_new_commits_make_a_round_due_with_specs_ran
    repo_repro_runner
    result = status(StubGitHub.new(pr: pr(head: 'h9')), '--json')

    assert_equal 0, @exit
    assert_equal [true, 'ran', nil, true, 'h1', 'h9', 1, 'open'], result.values_at('due', 'specs', 'static_reason', 'new_commits', 'since', 'head', 'next_round', 'state')
    assert_match(/new commits since h1/, result['reason'])
  end

  def repo_repro_runner = repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, '-e', 'exit 0'])

  def reviewer_snapshot(login = 'reviewer') = @site.touch(KEY, 'github/snapshot', { 'viewer' => login })

  def thread(id, login, at = '2026-01-15T00:00:00Z') = { 'id' => id, 'user' => { 'login' => login }, 'created_at' => at }

  def answer(id, to, at = '2026-02-01T00:00:00Z', login: 'Author') = thread(id, login, at).merge('in_reply_to_id' => to)

  def test_replies_on_the_reviewers_threads_make_a_round_due_with_static_specs
    repo_repro_runner
    reviewer_snapshot('Reviewer')
    result = status(StubGitHub.new(items: { 'pulls/N/comments' => [thread(1, 'reviewer'), answer(2, 1)] }), '--json')

    assert_equal 0, @exit
    assert_equal [true, false, 1, 1, 'static', 'replies only, no new code'],
                 result.values_at('due', 'new_commits', 'author_activity', 'activity_on_reviewer_threads', 'specs', 'static_reason')
    assert_equal "1 author reply on the reviewer's threads since 2026-01-01T00:00:00Z", result['reason']
  end

  def test_replies_on_bot_threads_other_reviews_and_top_level_comments_do_not_count
    reviewer_snapshot
    @site.touch(KEY, 'findings/f1', { 'subject' => 'nil deref' })
    comments = [thread(1, 'reviewer'), thread(5, 'coderabbitai[bot]'), answer(6, 5), thread(7, 'someone'), answer(8, 7), answer(9, 1, '2025-12-31T00:00:00Z')]
    items = { 'pulls/N/comments' => comments }.merge(reply('issues/N/comments', '2026-02-01T00:00:00Z')).merge(reply('pulls/N/reviews', '2026-02-03T00:00:00Z', field: 'submitted_at'))
    result = status(StubGitHub.new(items:), '--json')

    assert_equal [1, false, 4, 0], [@exit, result['due'], result['author_activity'], result['activity_on_reviewer_threads']]
    assert_equal "no new commits and no author replies on the reviewer's threads since 2026-01-01T00:00:00Z", result['reason']
  end

  def test_no_page_threads_or_findings_is_not_due_whatever_the_author_said
    reviewer_snapshot
    items = { 'pulls/N/comments' => [thread(5, 'coderabbitai[bot]'), answer(6, 5)] }.merge(reply('issues/N/comments', '2026-02-01T00:00:00Z'))
    result = status(StubGitHub.new(items:), '--json')

    assert_equal [1, false, 2], [@exit, result['due'], result['author_activity']]
    assert_equal 'no new commits and no page threads or findings', result['reason']
  end

  def test_new_commits_are_due_without_page_threads_or_findings
    reviewer_snapshot

    assert status(StubGitHub.new(pr: pr(head: 'h9')), '--json')['due']
  end

  def test_without_a_sync_snapshot_no_thread_is_the_reviewers
    @site.touch(KEY, 'findings/f1', { 'subject' => 'nil deref' })
    result = status(StubGitHub.new(items: { 'pulls/N/comments' => [thread(1, 'reviewer'), answer(2, 1)] }), '--json')

    assert_equal [false, 1, 0], result.values_at('due', 'author_activity', 'activity_on_reviewer_threads')
    assert_match(/\(no sync snapshot names the reviewer\)\z/, result['reason'])
  end

  def test_findings_lists_the_page_findings_without_sync_or_github
    @site.touch(KEY, 'findings/f1', { 'subject' => 'nil deref', 'label' => 'issue', 'tag' => 'blocking', 'file' => 'a.rb', 'line' => 3, 'decision' => 'approved', 'body' => 'long' })
    @site.touch(KEY, 'gh/f1', { 'state' => 'pending', 'thread_id' => 'PRRT_1', 'comment_id' => 11 })
    @site.touch(KEY, 'findings/r2-f1', { 'subject' => 'race', 'round' => 2 })
    github = StubGitHub.new
    writes = @site.writes.size
    rows = JSON.parse(round_cli('findings', KEY, '--json', github:))

    assert_equal 0, @exit
    assert_equal [{ 'id' => 'f1', 'subject' => 'nil deref', 'label' => 'issue', 'tag' => 'blocking', 'file' => 'a.rb', 'line' => 3, 'decision' => 'approved', 'round' => nil, 'github' => 'pending', 'thread' => 'PRRT_1' },
                  { 'id' => 'r2-f1', 'subject' => 'race', 'label' => nil, 'tag' => nil, 'file' => nil, 'line' => nil, 'decision' => nil, 'round' => 2, 'github' => 'none', 'thread' => nil }], rows
    assert_equal ["f1 (github pending): nil deref\nr2-f1 (github none): race\n"], [round_cli('findings', KEY, github:)]
    assert_empty github.paths
    assert_equal writes, @site.writes.size
  end

  def test_review_comments_and_reviews_by_the_author_count
    items = reply('issues/N/comments', '2026-02-01T00:00:00Z').merge(reply('pulls/N/comments', '2026-02-02T00:00:00Z')).merge(reply('pulls/N/reviews', '2026-02-03T00:00:00Z', field: 'submitted_at'))

    assert_equal 3, status(StubGitHub.new(items:), '--json')['author_activity']
  end

  def test_nothing_new_is_not_due
    out = status(StubGitHub.new)

    assert_equal 1, @exit
    assert_equal "not due: no new commits and no page threads or findings (no sync snapshot names the reviewer)\n", out
  end

  def test_activity_by_others_or_before_the_build_does_not_count
    items = reply('issues/N/comments', '2026-02-01T00:00:00Z', login: 'someone').merge(reply('pulls/N/comments', '2025-12-31T00:00:00Z')).merge(reply('pulls/N/reviews', nil, field: 'submitted_at'))
    result = status(StubGitHub.new(items:), '--json')

    assert_equal [1, false, 0], [@exit, result['due'], result['author_activity']]
  end

  def test_a_closed_or_merged_pull_request_is_not_due
    states = [pr(head: 'h9', state: 'closed'), pr(head: 'h9', state: 'closed', merged: true)].map do |data|
      result = status(StubGitHub.new(pr: data, items: reply('issues/N/comments', '2026-02-01T00:00:00Z')), '--json')
      [@exit, result['due'], result['state'], result['reason']]
    end

    assert_equal [[1, false, 'closed', 'the pull request is closed'], [1, false, 'merged', 'the pull request is merged']], states
  end

  def test_a_github_failure_propagates
    assert_raises(GitHubError) { status(StubGitHub.new(fail: true)) }
  end

  def test_the_last_round_replaces_the_build_as_the_starting_point
    repo_repro_runner
    record_round(number: 1, head: 'h5')
    File.write(File.join(@state.dir, 'rounds.json'), JSON.generate(rounds_file.merge('rounds' => [{ 'round' => 1, 'head' => 'h5', 'session' => nil, 'at' => '2026-03-01T00:00:00Z' }])))
    old = reply('issues/N/comments', '2026-02-01T00:00:00Z')
    result = status(StubGitHub.new(pr: pr(head: 'h5'), items: old), '--json')

    assert_equal [1, false, 'h5', 0, 2], [@exit, result['due'], result['since'], result['author_activity'], result['next_round']]
  end

  def test_the_build_time_falls_back_to_the_file_time
    write_review(REVIEW.except('built_at'))
    File.utime(Time.utc(2026, 5, 1), Time.utc(2026, 5, 1), File.join(@state.dir, 'build', 'review-data.json'))
    result = status(StubGitHub.new(items: reply('issues/N/comments', '2026-04-01T00:00:00Z')), '--json')

    assert_equal 0, result['author_activity']
  end

  def test_no_reviewed_head_is_refused
    write_review(REVIEW.merge('pr' => REVIEW['pr'].except('head_sha')))

    assert_raises(Refused) { status(StubGitHub.new) }
  end

  def test_no_review_at_all_is_refused
    FileUtils.rm_rf(File.join(@state.dir, 'build'))

    assert_raises(Refused) { status(StubGitHub.new) }
  end

  def test_specs_are_static_when_the_repo_says_so
    repo_settings('specs' => 'static')
    result = status(StubGitHub.new(pr: pr(head: 'h9')), '--json')

    assert_equal ['static', 'specs are not run for this repository'], result.values_at('specs', 'static_reason')
  end

  def test_status_static_says_the_round_was_started_without_a_stack
    repo_repro_runner
    result = status(StubGitHub.new(pr: pr(head: 'h9')), '--json', '--static')

    assert_equal [true, 'static', 'the round was started without a stack'], result.values_at('due', 'specs', 'static_reason')
  end

  def test_specs_are_static_without_a_repro_runner
    result = status(StubGitHub.new(pr: pr(head: 'h9')), '--json')

    assert_equal ['static', 'no repro runner is configured'], result.values_at('specs', 'static_reason')
  end

  def test_status_reports_the_reviewer_model
    repo_settings('reviewer_model' => 'big-model')
    result = status(StubGitHub.new, '--json')

    assert_equal 'big-model', result['reviewer_model']
    refute result.key?('resume_command')
  end

  def test_status_asks_github_about_the_pull_request_number
    github = StubGitHub.new
    status(github)

    assert_equal %w[pulls/7 issues/7/comments pulls/7/comments pulls/7/reviews], github.paths
  end

  def test_file_at_reads_a_file_as_of_a_commit
    root = make_git_repo
    vcs = GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: root)

    assert_equal ["v1\n", "v2\n", nil], [vcs.file_at(@shas[0], 'lib.txt'), vcs.file_at(@shas[1], 'lib.txt'), vcs.file_at(@shas[0], 'other.txt')]
  end

  def test_file_at_refuses_an_unknown_commit
    root = make_git_repo

    assert_raises(Refused) { GenerateReviewArtifact::ReproVcs.locate('acme/shop', start: root).file_at('f' * 40, 'lib.txt') }
  end

  def specs_repo
    root = make_git_repo
    commit = lambda do |files, message|
      put(root, files)
      sh('git', '-C', root, 'add', '-A')
      sh('git', '-C', root, 'commit', '-q', '-m', message)
      sh('git', '-C', root, 'rev-parse', 'HEAD').strip
    end
    since = commit.call({ 'lib.txt' => "v1\n", 'spec/a_spec.rb' => "want lib.txt=v2\n", 'spec/c_spec.rb' => "want lib.txt=v1\n" }, 'c4')
    head = commit.call({ 'lib.txt' => "v2\n", 'spec/b_spec.rb' => "want lib.txt=v2\n" }, 'c5')
    link_review(root)
    write_review(REVIEW.merge('pr' => REVIEW['pr'].merge('head_sha' => head)))
    File.write(File.join(@state.dir, 'rounds.json'), JSON.generate('round' => 1, 'reviewed_head' => since, 'rounds' => [{ 'round' => 1, 'head' => since, 'session' => nil, 'at' => 'x' }]))
    [since, head]
  end

  def test_specs_run_at_the_reviewed_head_and_at_the_head
    specs_repo
    auto_config
    out = round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb', '--spec-path', 'spec/c_spec.rb')

    assert_equal 0, @exit
    assert_equal "spec/a_spec.rb: failed → passed (red→green)\nspec/c_spec.rb: passed → failed (green→red)\n", out
    assert File.file?(File.join(@state.dir, 'round-specs', '2', '0-head.json'))
  end

  def test_a_spec_missing_at_the_reviewed_head_runs_only_at_the_head
    specs_repo
    auto_config
    out = round_cli('specs', KEY, '--spec-path', 'spec/b_spec.rb', '--json')

    assert_equal [{ 'path' => 'spec/b_spec.rb', 'old' => 'absent', 'new' => 'passed', 'result' => 'new, green' }], JSON.parse(out)
    refute File.exist?(File.join(@state.dir, 'round-specs', '2', '0-since.json'))
  end

  def test_specs_with_since_and_head_options_and_the_command_runner
    since, head = specs_repo
    File.delete(File.join(@state.dir, 'rounds.json'))
    script = File.join(@tmp, 'rev.rb')
    File.write(script, "exit(ARGV[0] == #{since.inspect} ? 1 : 0)\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, script, '{rev}'])
    out = round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb', '--since', since, '--head', head)

    assert_equal "spec/a_spec.rb: failed → passed (red→green)\n", out
  end

  def test_specs_exit_three_when_a_run_errors
    specs_repo
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, '-e', 'exit 2'])
    out = round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb')

    assert_equal 3, @exit
    assert_match(/error → error \(error\)/, out)
  end

  def test_specs_say_why_a_side_errored
    since, = specs_repo
    script = File.join(@tmp, 'rev.rb')
    File.write(script, "if ARGV[0] == #{since.inspect} then warn 'database is not ready'; exit 3 end\n")
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, script, '{rev}'])
    out = round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb')
    stored = JSON.parse(File.read(File.join(@state.dir, 'round-specs', '2', 'results.json'))).first
    json = JSON.parse(round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb', '--json')).first

    assert_equal "spec/a_spec.rb: error → passed (error)\n  since: runner could not run: database is not ready\n", out
    assert_equal ['runner could not run: database is not ready', false], [stored['old_reason'], stored.key?('new_reason')]
    assert_equal stored, json
  end

  def test_specs_say_why_both_sides_errored
    specs_repo
    repo_config('runner' => 'command', 'classifier' => 'exit_code', 'command' => [RbConfig.ruby, '-e', 'warn "no stack"; exit 3'])
    out = round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb')

    assert_equal "spec/a_spec.rb: error → error (error)\n  since: runner could not run: no stack; head: runner could not run: no stack\n", out
  end

  def test_specs_without_a_runner_are_refused
    specs_repo
    error = assert_raises(Refused) { round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb') }

    assert_equal 'no repro runner configured: set repro.runner (config show --repo)', error.message
  end

  def test_specs_whose_checkout_is_gone_are_refused_before_running
    specs_repo
    auto_config
    gone = File.join(@tmp, 'gone')
    File.write(File.join(@state.dir, 'checkout.json'), JSON.generate('dir' => gone))
    error = assert_raises(Refused) { round_cli('specs', KEY, '--spec-path', 'spec/a_spec.rb') }

    assert_equal "the checkout for #{KEY} at #{gone} is gone: run review-page checkout up #{KEY}", error.message
    refute Dir.exist?(File.join(@state.dir, 'round-specs'))
  end

  def test_specs_for_a_file_missing_at_the_head_are_refused
    specs_repo
    auto_config

    assert_raises(Refused) { round_cli('specs', KEY, '--spec-path', 'spec/none_spec.rb') }
  end

  def test_specs_need_a_spec_path_and_a_safe_one
    specs_repo
    auto_config

    assert_raises(Usage) { round_cli('specs', KEY) }
    assert_raises(Refused) { round_cli('specs', KEY, '--spec-path', '../x_spec.rb') }
  end

  def test_round_is_a_built_in_verb_an_extension_cannot_take
    GenerateReviewArtifact::Registry.reset!

    assert_raises(GenerateReviewArtifact::ExtensionError) { GenerateReviewArtifact::Registry.register_verb('round', usage: 'round') { nil } }
  ensure
    GenerateReviewArtifact::Registry.reset!
  end
end
